-- Measures the query behind each main screen, as a signed-in user (row level
-- security in force) and as the table owner (no row level security).
-- Usage: psql -v label=naive -f sql/05_benchmark.sql
--
-- Each query runs 9 times; the first is discarded as warm-up and the median of
-- the rest is kept. Absolute times depend on the machine: compare ratios, and
-- only between runs on the same machine.

\set ON_ERROR_STOP on
set client_min_messages = warning;

create table if not exists bench.screens (
  ord integer primary key,
  name text not null,
  sql text not null
);

create table if not exists bench.results (
  label text not null,
  screen text not null,
  ord integer not null,
  caller text not null,
  median_ms numeric(10, 2) not null,
  primary key (label, screen, caller)
);

-- What the signed-in user can see, fingerprinted. Faster policies are only
-- acceptable if this is identical before and after.
create table if not exists bench.visibility (
  label text not null,
  table_name text not null,
  visible_rows bigint not null,
  fingerprint text not null,
  primary key (label, table_name)
);

grant select on bench.screens to app_user;
grant insert on bench.results to app_user;
grant insert on bench.visibility to app_user;
delete from bench.visibility where label = :'label';

create or replace function bench.median_ms(query text, runs integer default 9)
returns numeric
language plpgsql
as $$
declare
  started timestamptz;
  times numeric[] := '{}';
begin
  for i in 1..runs loop
    started := clock_timestamp();
    execute query;
    if i > 1 then
      times := times || (extract(epoch from clock_timestamp() - started) * 1000)::numeric;
    end if;
  end loop;
  return (select percentile_cont(0.5) within group (order by t) from unnest(times) t);
end;
$$;

grant execute on function bench.median_ms(text, integer) to app_user;

delete from bench.results where label = :'label';
truncate bench.screens;

select bench.uid('community', 1) as big_community,
       bench.uid('forum', 1) as big_forum,
       (select q.id from app.questions q
        where q.community_id = bench.uid('community', 1)
        order by q.answer_count desc, q.id limit 1) as busy_question
\gset

insert into bench.screens values
  (1, 'Community feed',
   format('select id, title from app.questions where community_id = %L
           order by last_activity_at desc, id desc limit 20', :'big_community')),
  (2, 'Community feed, page 100 (offset)',
   format('select id, title from app.questions where community_id = %L
           order by last_activity_at desc, id desc limit 20 offset 1980', :'big_community')),
  (4, 'Forum feed',
   format('select id, title from app.questions where forum_id = %L
           order by last_activity_at desc, id desc limit 20', :'big_forum')),
  (5, 'Search by tag',
   $q$select id, title from app.questions where tags @> array['hplc']
      order by last_activity_at desc limit 20$q$),
  (6, 'Question: answers',
   format('select id, body from app.answers where question_id = %L
           order by created_at', :'busy_question'));

-- Sign in as the benchmark subject, the way PostgREST does it.
set role app_user;
select set_config('app.user_id', (select user_id::text from bench.subject), false) as signed_in
\gset

insert into bench.visibility
select :'label', 'questions', count(*), md5(string_agg(id::text, ',' order by id))
from app.questions
union all
select :'label', 'answers', count(*), md5(string_agg(id::text, ',' order by id))
from app.answers;

select to_regprocedure('app.community_questions(uuid,timestamptz,uuid,integer)') is not null
  as has_cursor_function
\gset

\if :has_cursor_function
  -- The cursor a client would hold after scrolling 99 pages.
  select last_activity_at as cursor_ts, id as cursor_id
  from app.questions
  where community_id = :'big_community'
  order by last_activity_at desc, id desc
  offset 1979 limit 1
  \gset
  reset role;
  insert into bench.screens values
    (3, 'Community feed, page 100 (cursor)',
     format('select * from app.community_questions(%L, %L, %L, 20)',
            :'big_community', :'cursor_ts', :'cursor_id'));
  set role app_user;
\endif

insert into bench.results
select :'label', name, ord, 'signed-in user', bench.median_ms(sql)
from bench.screens order by ord;

\echo
\echo Plan of the tag search as the signed-in user:
explain (analyze, costs off, timing off, summary off)
select id, title from app.questions where tags @> array['hplc']
order by last_activity_at desc limit 20;

reset role;

insert into bench.results
select :'label', name, ord, 'owner (no RLS)', bench.median_ms(sql)
from bench.screens order by ord;

\echo
\echo Results for this run (milliseconds, median of 8):
select screen,
       max(median_ms) filter (where caller = 'signed-in user') as signed_in_user,
       max(median_ms) filter (where caller = 'owner (no RLS)') as owner_no_rls
from bench.results
where label = :'label'
group by screen, ord
order by ord;
