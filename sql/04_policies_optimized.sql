-- Version 2 of the read policies: same meaning, fixed cost per statement.
--
-- Instead of asking "may I see THIS row?" three times per row, compute three
-- small sets about the caller ONCE, then compare each row against them.
-- Wrapped in (select ...), each function becomes an InitPlan: PostgreSQL runs
-- it a single time before the scan.

-- Restricted communities the caller cannot see. A deny-list, not an
-- allow-list: restricted communities are few, so this stays short as the
-- platform grows, while "communities I can see" would grow with every new one.
create or replace function app.my_hidden_community_ids()
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(c.id), '{}')
  from app.communities c
  where c.visibility = 'restricted'
    and not exists (
      select 1 from app.community_members m
      where m.community_id = c.id
        and m.user_id = app.current_user_id()
    );
$$;

create or replace function app.my_blocked_user_ids()
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(blocked_id), '{}')
  from app.user_blocks
  where blocker_id = app.current_user_id();
$$;

create or replace function app.my_moderated_community_ids()
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(community_id), '{}')
  from app.community_members
  where user_id = app.current_user_id()
    and role in ('moderator', 'admin');
$$;

grant execute on function app.my_hidden_community_ids(),
                          app.my_blocked_user_ids(),
                          app.my_moderated_community_ids() to app_user;

-- The ::uuid[] cast is required: without it, "x <> all ((select f()))" compares
-- against each ROW of the subquery and fails with "uuid <> uuid[]".
--
-- "author_id is null" is load-bearing: content from deleted accounts has a null
-- author, and null <> all(array) is null, which hides the row. The defect is
-- invisible for readers who have blocked nobody (against an empty array,
-- <> all is true even for null).
drop policy if exists "members read visible questions" on app.questions;
create policy "members read visible questions"
  on app.questions for select to app_user
  using (
    community_id <> all ((select app.my_hidden_community_ids())::uuid[])
    and (
      author_id is null
      or author_id <> all ((select app.my_blocked_user_ids())::uuid[])
      or community_id = any ((select app.my_moderated_community_ids())::uuid[])
    )
  );

drop policy if exists "members read visible answers" on app.answers;
create policy "members read visible answers"
  on app.answers for select to app_user
  using (
    community_id <> all ((select app.my_hidden_community_ids())::uuid[])
    and (
      author_id is null
      or author_id <> all ((select app.my_blocked_user_ids())::uuid[])
      or community_id = any ((select app.my_moderated_community_ids())::uuid[])
    )
  );

-- The community feed had no index at all. Feed indexes end in id, in the
-- feed's direction, so every row has a unique position (cursor pagination
-- needs this) and rows come out of the index already in final order.
create index if not exists questions_community_feed_idx
  on app.questions (community_id, last_activity_at desc, id desc);

drop index if exists app.questions_forum_activity_idx;
create index if not exists questions_forum_feed_idx
  on app.questions (forum_id, last_activity_at desc, id desc);

-- Cursor pagination. SECURITY INVOKER (the default): it runs as the caller,
-- under the caller's row level security, exactly like a direct query.
create or replace function app.community_questions(
  target_community_id uuid,
  cursor_activity timestamptz default null,
  cursor_id uuid default null,
  page_size integer default 20
)
returns table (id uuid, title text, last_activity_at timestamptz)
language plpgsql
stable
as $$
begin
  -- Half a cursor would match nothing and look like the end of the feed.
  if (cursor_activity is null) <> (cursor_id is null) then
    raise exception 'A cursor needs both its timestamp and its id, or neither'
      using errcode = '22023';
  end if;

  return query
    select q.id, q.title, q.last_activity_at
    from app.questions q
    where q.community_id = target_community_id
      -- Written as a row comparison so PostgreSQL seeks straight to the
      -- position in the index. The expanded form (a < x or (a = x and b < y))
      -- becomes a filter and reads every earlier row, like OFFSET.
      and (cursor_activity is null
           or (q.last_activity_at, q.id) < (cursor_activity, cursor_id))
    order by q.last_activity_at desc, q.id desc
    limit least(greatest(page_size, 1), 50);
end;
$$;

grant execute on function app.community_questions(uuid, timestamptz, uuid, integer) to app_user;

analyze;
