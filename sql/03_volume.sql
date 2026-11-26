-- Synthetic volume with the uneven shape of a real community platform:
-- 15,000 users, one large community and a long tail of small ones,
-- one community in eight restricted, 25,000 questions, 70,000 answers,
-- 2,000 blocks.
--
-- Deterministic by construction: every id and every "random" choice is a hash
-- of the row number, so two loads produce identical data and two benchmark
-- runs always measure the same workload. (random() with setseed is fragile:
-- one volatile call that is not tied to its row is evaluated once per query.)

\set ON_ERROR_STOP on

-- A number in [0, n) derived from a label. Same label, same number.
create or replace function bench.pick(label text, n integer)
returns integer
language sql
immutable
as $$
  select (((hashtext(label)::bigint % n) + n) % n)::integer;
$$;

create or replace function bench.uid(kind text, n integer)
returns uuid
language sql
immutable
as $$
  select md5(kind || ':' || n)::uuid;
$$;

truncate app.answer_likes, app.user_blocks, app.answers, app.questions,
         app.forums, app.community_members, app.communities, app.profiles cascade;

insert into app.profiles (id, username, display_name, knowledge_area, created_at)
select bench.uid('user', i),
       'user_' || i,
       'User ' || i,
       (array['biology','chemistry','physics','statistics','medicine','engineering'])
         [1 + bench.pick('area' || i, 6)],
       timestamptz '2026-01-01' + bench.pick('joined' || i, 200) * interval '1 day'
from generate_series(1, 15000) i;

-- Community 1 is the large public one. Every eighth community is restricted.
insert into app.communities (id, slug, name, visibility)
select bench.uid('community', i),
       'community-' || i,
       'Community ' || i,
       case when i % 8 = 0 then 'restricted' else 'public' end::app.community_visibility
from generate_series(1, 400) i;

-- About 5,750 people in the large community...
insert into app.community_members (community_id, user_id, role)
select bench.uid('community', 1),
       bench.uid('user', i),
       case when bench.pick('mod1-' || i, 400) = 0 then 'moderator' else 'member' end::app.community_role
from generate_series(1, 15000) i
where bench.pick('big' || i, 15000) < 5753;

-- ...and everyone in up to three of the 399 small ones.
insert into app.community_members (community_id, user_id, role)
select bench.uid('community', 2 + bench.pick('small' || i || '-' || k, 399)),
       bench.uid('user', i),
       case when bench.pick('mod' || i || '-' || k, 60) = 0 then 'moderator' else 'member' end::app.community_role
from generate_series(1, 15000) i, generate_series(1, 3) k
on conflict do nothing;

update app.communities c
set member_count = m.n
from (select community_id, count(*) as n from app.community_members group by community_id) m
where m.community_id = c.id;

insert into app.forums (id, community_id, slug, name, position)
select bench.uid('forum', (c - 1) * 3 + k),
       bench.uid('community', c),
       'forum-' || k,
       'Forum ' || k,
       k
from generate_series(1, 400) c, generate_series(1, 3) k;

-- One question in six goes to the large community.
with q as (
  select i,
         case when i % 6 = 0 then 1 else 2 + bench.pick('qc' || i, 399) end as c,
         1 + bench.pick('qf' || i, 3) as f,
         bench.pick('qn' || i, 4) as tag_count,
         timestamptz '2026-01-01' + bench.pick('qt' || i, 300 * 86400) * interval '1 second' as created
  from generate_series(1, 25000) i
)
insert into app.questions (id, forum_id, community_id, author_id, title, body, tags, created_at, last_activity_at)
select bench.uid('question', q.i),
       bench.uid('forum', (q.c - 1) * 3 + q.f),
       bench.uid('community', q.c),
       bench.uid('user', 1 + bench.pick('qa' || q.i, 15000)),
       'Question number ' || q.i || ' about a method',
       'Body of question ' || q.i,
       array(
         select distinct (array[
           'hplc','pcr','statistics','r','python','spss','microscopy','elisa',
           'western-blot','crispr','cell-culture','flow-cytometry','mass-spec','nmr',
           'gis','matlab','latex','ethics','sampling','regression','anova','qpcr',
           'bioinformatics','genomics','proteomics','ecology','epidemiology','survey',
           'thesis','peer-review','funding','grant-writing','teaching','lab-safety',
           'imaging','modeling','simulation','machine-learning','data-viz','sql'
         ])[1 + bench.pick('tag' || q.i || '-' || k, 40)]
         from generate_series(1, q.tag_count) k
       ),
       q.created,
       q.created + bench.pick('qact' || q.i, 30 * 86400) * interval '1 second'
from q;

-- Answers know their community, copied from the question (a trigger does this
-- in the real schema).
with a as (
  select i, 1 + bench.pick('aq' || i, 25000) as qn
  from generate_series(1, 70000) i
)
insert into app.answers (id, question_id, community_id, author_id, body, created_at)
select bench.uid('answer', a.i),
       q.id,
       q.community_id,
       -- One answer in fifty belongs to a deleted account.
       case when bench.pick('del' || a.i, 50) = 0 then null
            else bench.uid('user', 1 + bench.pick('aa' || a.i, 15000)) end,
       'Answer ' || a.i,
       q.created_at + bench.pick('at' || a.i, 7 * 86400) * interval '1 second'
from a
join app.questions q on q.id = bench.uid('question', a.qn);

update app.questions q
set answer_count = s.n
from (select question_id, count(*) as n from app.answers group by question_id) s
where s.question_id = q.id;

insert into app.user_blocks (blocker_id, blocked_id)
select bench.uid('user', 1 + bench.pick('b1-' || i, 15000)),
       bench.uid('user', 1 + bench.pick('b2-' || i, 15000))
from generate_series(1, 2000) i
where bench.pick('b1-' || i, 15000) <> bench.pick('b2-' || i, 15000)
on conflict do nothing;

-- The person the benchmark signs in as: an ordinary member of the large
-- community who has blocked somebody (an empty block list hides some defects).
drop table if exists bench.subject;
create table bench.subject as
select m.user_id
from app.community_members m
where m.community_id = bench.uid('community', 1)
  and m.role = 'member'
order by m.user_id
limit 1;

insert into app.user_blocks (blocker_id, blocked_id)
select s.user_id, bench.uid('user', 7) from bench.subject s
where s.user_id <> bench.uid('user', 7)
on conflict do nothing;

grant select on bench.subject to app_user;
grant execute on all functions in schema bench to app_user;

analyze;

select 'profiles' as table_name, count(*) from app.profiles
union all select 'communities', count(*) from app.communities
union all select 'community_members', count(*) from app.community_members
union all select 'questions', count(*) from app.questions
union all select 'answers', count(*) from app.answers
union all select 'user_blocks', count(*) from app.user_blocks;
