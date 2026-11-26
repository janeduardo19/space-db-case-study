-- Simplified schema of the Space community platform (8 of its 20 tables).
-- Plain PostgreSQL 14+: the Supabase-specific parts (auth schema, storage,
-- generated API) are replaced by a small stand-in for "who is calling".

drop schema if exists app cascade;
drop schema if exists bench cascade;
create schema app;
create schema bench;

-- In Supabase this is auth.uid(), read from the request's JWT.
-- Here the caller is whatever the session sets in app.user_id.
create function app.current_user_id()
returns uuid
language sql
stable
as $$
  select nullif(current_setting('app.user_id', true), '')::uuid;
$$;

create type app.community_visibility as enum ('public', 'restricted');
create type app.community_role as enum ('member', 'moderator', 'admin');
create type app.question_status as enum ('open', 'answered', 'closed');

create table app.profiles (
  id uuid primary key,
  username text not null unique
    constraint username_format check (username ~ '^[a-z0-9_]{3,30}$'),
  display_name text not null
    constraint display_name_length check (char_length(display_name) between 1 and 80),
  knowledge_area text,
  created_at timestamptz not null default now()
);

create table app.communities (
  id uuid primary key,
  slug text not null unique,
  name text not null,
  visibility app.community_visibility not null default 'public',
  member_count integer not null default 0
    constraint member_count_not_negative check (member_count >= 0),
  created_at timestamptz not null default now()
);

create table app.community_members (
  community_id uuid not null references app.communities (id) on delete cascade,
  user_id uuid not null references app.profiles (id) on delete cascade,
  role app.community_role not null default 'member',
  joined_at timestamptz not null default now(),
  primary key (community_id, user_id)
);

-- "Which communities am I in?" is asked by every policy below.
create index community_members_user_idx on app.community_members (user_id);

create table app.forums (
  id uuid primary key,
  community_id uuid not null references app.communities (id) on delete cascade,
  slug text not null,
  name text not null,
  position integer not null default 0,
  constraint forum_slug_unique_in_community unique (community_id, slug)
);

create table app.questions (
  id uuid primary key,
  forum_id uuid not null references app.forums (id) on delete cascade,
  -- Denormalized from the forum so that read policies need no join.
  -- In the real schema a trigger fills it and clients cannot write it.
  community_id uuid not null references app.communities (id) on delete cascade,
  -- Null once the author deletes their account: the content stays, anonymized.
  author_id uuid references app.profiles (id) on delete set null,
  title text not null
    constraint title_length check (char_length(title) between 10 and 200),
  body text not null,
  tags text[] not null default '{}'
    constraint question_tag_count check (cardinality(tags) <= 5),
  status app.question_status not null default 'open',
  answer_count integer not null default 0,
  created_at timestamptz not null default now(),
  last_activity_at timestamptz not null default now()
);

create table app.answers (
  id uuid primary key,
  question_id uuid not null references app.questions (id) on delete cascade,
  community_id uuid not null references app.communities (id) on delete cascade,
  author_id uuid references app.profiles (id) on delete set null,
  body text not null,
  created_at timestamptz not null default now()
);

create table app.user_blocks (
  blocker_id uuid not null references app.profiles (id) on delete cascade,
  blocked_id uuid not null references app.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint cannot_block_self check (blocker_id <> blocked_id)
);

create table app.answer_likes (
  answer_id uuid not null references app.answers (id) on delete cascade,
  user_id uuid not null references app.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (answer_id, user_id)
);

-- Indexes the first version shipped with (before the performance step).
create index questions_forum_activity_idx on app.questions (forum_id, last_activity_at desc);
create index questions_tags_idx on app.questions using gin (tags);
create index answers_question_idx on app.answers (question_id, created_at);

-- The role every signed-in request runs as. Row level security applies to it.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'app_user') then
    create role app_user nologin;
  end if;
end $$;

grant usage on schema app, bench to app_user;
grant select on all tables in schema app to app_user;
grant execute on function app.current_user_id() to app_user;

alter table app.questions enable row level security;
alter table app.answers enable row level security;
