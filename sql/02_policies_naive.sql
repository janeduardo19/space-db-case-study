-- Version 1 of the read policies: correct, readable, and slow at volume.
-- Each helper runs its own query, and the policy calls them once PER ROW.

create or replace function app.can_view_community(target uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from app.communities c
    where c.id = target
      and (
        c.visibility = 'public'
        or exists (
          select 1 from app.community_members m
          where m.community_id = c.id
            and m.user_id = app.current_user_id()
        )
      )
  );
$$;

create or replace function app.has_blocked(target uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from app.user_blocks
    where blocker_id = app.current_user_id()
      and blocked_id = target
  );
$$;

create or replace function app.can_moderate_community(target uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from app.community_members
    where community_id = target
      and user_id = app.current_user_id()
      and role in ('moderator', 'admin')
  );
$$;

grant execute on function app.can_view_community(uuid),
                          app.has_blocked(uuid),
                          app.can_moderate_community(uuid) to app_user;

drop policy if exists "members read visible questions" on app.questions;
create policy "members read visible questions"
  on app.questions for select to app_user
  using (
    app.can_view_community(community_id)
    and (not app.has_blocked(author_id) or app.can_moderate_community(community_id))
  );

drop policy if exists "members read visible answers" on app.answers;
create policy "members read visible answers"
  on app.answers for select to app_user
  using (
    app.can_view_community(community_id)
    and (not app.has_blocked(author_id) or app.can_moderate_community(community_id))
  );
