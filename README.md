# PostgreSQL case study: data model and row level security at scale

A case study from **Space**, an early-stage mobile community platform for
academic and research communities (questions and answers, forums, community
walls), where I am a co-founder and designed the database and backend.

This repository does **not** contain the product's code. It contains a
simplified, runnable version of its core data model (8 of its 20 tables), a
deterministic synthetic data set, and a benchmark that reproduces one
optimization from the real project: making row level security fast without
changing what anyone can see.

**Stack:** PostgreSQL 15 · row level security · PL/pgSQL · versioned SQL
migrations · Supabase in the real project (replaced here by plain PostgreSQL)

## Results at a glance

Measured in the real project as a signed-in user, with row level security in
force, on a synthetic volume of 15,000 users, 25,000 questions and 70,000
answers. Median of 8 runs, development laptop.

| Screen                             | Before (ms) | After (ms) | Change     |
| ---------------------------------- | ----------: | ---------: | ---------- |
| Community feed                     |       45.65 |       0.46 | 99× faster |
| Community feed, page 100 (offset)  |       46.37 |       5.19 | 9× faster  |
| Community feed, page 100 (cursor)  |           — |       0.62 | new        |
| Search by tag                      |      467.71 |      10.18 | 46× faster |

The slowest screen went from about half a second to ten milliseconds, and the
existing visibility, blocking and moderation tests passed unchanged against the
new policies.

## The data model

```mermaid
erDiagram
    profiles ||--o{ community_members : "joins"
    communities ||--o{ community_members : "has"
    communities ||--o{ forums : "contains"
    forums ||--o{ questions : "contains"
    communities ||--o{ questions : "denormalized"
    profiles |o--o{ questions : "writes"
    questions ||--o{ answers : "receives"
    profiles |o--o{ answers : "writes"
    answers ||--o{ answer_likes : "receives"
    profiles ||--o{ answer_likes : "gives"
    profiles ||--o{ user_blocks : "blocks"

    profiles {
        uuid id PK
        text username UK
        text display_name
        text knowledge_area
    }
    communities {
        uuid id PK
        text slug UK
        enum visibility "public or restricted"
        int member_count
    }
    community_members {
        uuid community_id PK,FK
        uuid user_id PK,FK
        enum role "member, moderator, admin"
    }
    forums {
        uuid id PK
        uuid community_id FK
        text slug
    }
    questions {
        uuid id PK
        uuid forum_id FK
        uuid community_id FK
        uuid author_id FK "null after account deletion"
        text[] tags "at most 5"
        enum status
        timestamptz last_activity_at
    }
    answers {
        uuid id PK
        uuid question_id FK
        uuid community_id FK
        uuid author_id FK
    }
    answer_likes {
        uuid answer_id PK,FK
        uuid user_id PK,FK
    }
    user_blocks {
        uuid blocker_id PK,FK
        uuid blocked_id PK,FK
    }
```

The real schema adds moderation (reports, sanctions, an audit log), comments,
notifications and follows, a community notice board, images, usage quotas by
access tier, and an editable taxonomy of knowledge areas.

### Decisions worth explaining

**Relational, not a document database.** The data is relational in shape: a
question belongs to a forum, which belongs to a community; a membership joins a
person to a community and carries a role. The most common screen, a feed of
questions with authors and answer counts, is a join in every direction. In a
document store it becomes several round trips or a denormalized copy kept in
sync by hand.

**Authorization lives in the database.** There is no hand-written API: clients
query tables directly, and PostgreSQL decides row by row what each person may
read, through row level security. A bug in a screen cannot leak data, because
the database refuses rows the caller may not see.

**Deleting an account is a property of the schema.** Personal data goes with
`on delete cascade`. Content people wrote stays, anonymized, with
`on delete set null`. Under Brazil's data protection law (LGPD), forgetting to
delete orphaned personal data is the expensive failure, so the schema makes it
impossible rather than relying on application code.

**Rules are constraints, not client validation.** Length limits, formats, tag
counts and "you cannot block yourself" are named check constraints. Client
validation only improves the error message; the constraint holds no matter
which client writes the row.

**`community_id` is copied onto questions and answers.** Every read policy
needs to know which community a row belongs to. Without the copy, each policy
would join through forums for every row of every query. In the real schema a
trigger fills the column and clients cannot change it, because every policy
trusts it.

## The performance problem

The first version of the read policy on `questions` was correct and easy to
read:

```sql
using (
  app.can_view_community(community_id)
  and (not app.has_blocked(author_id) or app.can_moderate_community(community_id))
)
```

Each helper runs its own query, and a policy is evaluated **for every row a
query examines**. That alone is slow. What made the tag search catastrophic is
the order in which PostgreSQL evaluates conditions.

A policy is a security barrier: a user's own condition must not see a row
before the policy approves it, or it could leak information about rows the user
cannot read. So PostgreSQL runs the user's conditions after the policy, unless
their operators are **leakproof**. `=` on a uuid is leakproof; array containment
(`tags @> array['hplc']`) is not. The plan became:

```
Seq Scan on questions (actual rows=856 loops=1)
  Filter: (app.can_view_community(community_id)
           AND ((NOT app.has_blocked(author_id)) OR app.can_moderate_community(community_id))
           AND (tags @> '{hplc}'::text[]))
  Rows Removed by Filter: 24144
```

Three function calls for each of 25,000 rows, and only then the search. The
community feed had a simpler cause: there was no index on
`questions.community_id` at all.

### The fix: compute sets once per statement

```sql
using (
  community_id <> all ((select app.my_hidden_community_ids())::uuid[])
  and (
    author_id is null
    or author_id <> all ((select app.my_blocked_user_ids())::uuid[])
    or community_id = any ((select app.my_moderated_community_ids())::uuid[])
  )
)
```

Each function returns a small array about the caller. Wrapped in `(select …)`,
PostgreSQL runs it once, as an **InitPlan**, and then compares each row against
the result. The per-row cost drops from three queries to three array membership
tests:

```
Limit
  InitPlan 1 (returns $0)
  InitPlan 2 (returns $1)
  InitPlan 3 (returns $2)
  ->  Seq Scan on questions
        Filter: ((community_id <> ALL ($0)) AND ((author_id IS NULL) OR ...
```

Details that mattered:

- **A deny-list, not an allow-list.** `my_hidden_community_ids()` returns the
  restricted communities the caller *cannot* see. They are a minority, so the
  list stays short as the platform grows; "communities I can see" would grow
  with every public community.
- **The `::uuid[]` cast is required.** Without it, `ALL (subquery)` compares
  against each row of the subquery and fails with
  `operator does not exist: uuid <> uuid[]`.
- **`author_id is null` is load-bearing.** Content from deleted accounts has a
  null author, and `null <> all(array)` is null, which hides the row. Against an
  empty array the expression is true even for null, so the defect only appears
  for readers who have blocked someone. The benchmark user has blocked someone
  for that reason.
- **The trade-off is deliberate.** The three functions cost about 0.1 to 0.2 ms per
  statement, whatever the query returns. Screens that were already fast pay
  that. In exchange, the cost of the policies no longer grows with the number
  of rows a query examines.

### Cursor pagination instead of `OFFSET`

`OFFSET 1980` reads 2,000 rows and throws them away, so page 100 costs a
hundred pages of work. The feed functions take the sort key of the last row the
client already has:

```sql
where (q.last_activity_at, q.id) < (cursor_activity, cursor_id)
order by q.last_activity_at desc, q.id desc
limit 20
```

- The index matches the sort exactly and ends in `id`, so ties at a page
  boundary are neither skipped nor repeated.
- The comparison must stay written as a row. PostgreSQL uses
  `(a, b) < (x, y)` to seek straight to the position in the index; the
  logically identical `a < x or (a = x and b < y)` becomes a filter that reads
  every earlier row, as expensive as `OFFSET`.
- Half a cursor is refused with an error. A null half would match nothing and
  return an empty page that looks like the end of the feed.

## Measuring honestly

- **Measure as a signed-in user.** The benchmark runs every query twice: as
  `app_user` with row level security, and as the table owner, which bypasses it.
  Measuring only as the owner is the classic mistake: the numbers look excellent
  and describe a database no user will ever query.
- **Measure the same data twice.** In the real project the first comparison was
  wrong: the volume loader used `random()`, so "before" and "after" read
  different data sets. Here every id and every choice is a hash of the row
  number, so two loads are identical.
- **Prove the meaning did not change.** The benchmark fingerprints every row the
  signed-in user can see under each version of the policies. They must be
  identical, and they are.

## Reproduce it

Requires PostgreSQL 14 or later and `psql`. Run it against a **disposable local
database**: the scripts drop and recreate the `app` and `bench` schemas.

```bash
export PGHOST=localhost PGPORT=5432 PGUSER=postgres PGDATABASE=postgres
bash run.sh
```

It builds the schema, loads the synthetic volume (about 10 seconds), measures
with the original policies, applies the optimized ones, and measures again.
Output from my machine (PostgreSQL 15.8, Windows laptop), from
`results/comparison.txt`:

```
Rows the signed-in user can see (must be identical):
 table_name | before_rows | after_rows | same_rows
------------+-------------+------------+-----------
 questions  |       22372 |      22372 | identical
 answers    |       62666 |      62666 | identical

Signed-in user, milliseconds (median of 8):
              screen               | before_ms | after_ms |     change
-----------------------------------+-----------+----------+----------------
 Community feed                    |     49.12 |     0.25 | 196x faster
 Community feed, page 100 (offset) |     50.30 |     3.34 | 15x faster
 Community feed, page 100 (cursor) |           |     0.45 | new
 Forum feed                        |      0.44 |     0.28 | about the same
 Search by tag                     |    441.09 |     9.90 | 45x faster
 Question: answers                 |      0.43 |     0.28 | about the same
```

Absolute times depend on the machine and vary between runs (the slow tag search
ranged from about 290 to 440 ms here). Compare ratios, and only between runs on
the same machine.

## Known limitation

The tag search is fast now but still scans: `@>` is still not leakproof, so the
tag index cannot be used under row level security. Ten milliseconds at 25,000
questions is acceptable for a first release; at ten times the volume it will not
be. The next step is a `question_tags (tag, question_id)` table joined with `=`,
which is leakproof and can use an index.

## Repository layout

| File                           | What it does                                          |
| ------------------------------ | ----------------------------------------------------- |
| `sql/01_schema.sql`            | Tables, constraints, original indexes, the `app_user` role |
| `sql/02_policies_naive.sql`    | First version of the read policies (per-row functions) |
| `sql/03_volume.sql`            | Deterministic synthetic volume                        |
| `sql/04_policies_optimized.sql`| Set-based policies, feed indexes, cursor pagination   |
| `sql/05_benchmark.sql`         | Median timings as signed-in user and as owner, plans, visibility fingerprint |
| `sql/06_compare.sql`           | Before/after table                                    |
| `run.sh`                       | Runs everything in order                              |
| `results/`                     | Output from my machine                                |

## In the real project

The production schema is a sequence of versioned migrations (37 at the time of
writing) with an automated test suite of 500+ tests, including catalog tests
that fail when any table lacks row level security or any function is
executable by signed-out visitors, now or in the future. When a new test passed
on its first run, the rule it guards was broken on purpose in a local database
to prove the test notices.
