-- Closes a privilege escalation: ten tables had no row-level security, so any signed-in user could
-- insert an admin row for themselves in role_assignment and then read every seeker.
-- Mirrors db/schema.sql; scripts/validate-db.sh checks that the migrations and the schema agree.

-- Both run as the owner: role_assignment's own policies call is_admin(), which would otherwise recurse.
create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from role_assignment
    where user_id = current_app_user_id() and role = 'admin'
  )
$$;

create or replace function visible_center_ids() returns setof uuid
language sql stable security definer set search_path = public, pg_temp as $$
  select c.id from center c where is_admin()
  union
  select ra.center_id from role_assignment ra
   where ra.user_id = current_app_user_id() and ra.center_id is not null
  union
  select c.id from role_assignment ra
   join center c on c.region_id = ra.region_id
   where ra.user_id = current_app_user_id() and ra.role = 'regional_coordinator'
$$;

-- These two read role_assignment as the owner; they only ever answer about the caller.
revoke execute on function is_admin(), visible_center_ids() from public, anon;

-- Who may do what. Only an admin can grant or change roles; everyone else sees just their own.
alter table role_assignment enable row level security;
create policy role_assignment_read_own on role_assignment for select using (user_id = current_app_user_id());
create policy role_assignment_admin on role_assignment for all using ((select is_admin())) with check ((select is_admin()));

alter table app_user enable row level security;
create policy app_user_read_own on app_user for select using (id = current_app_user_id());
create policy app_user_admin on app_user for all using ((select is_admin())) with check ((select is_admin()));

alter table push_subscription enable row level security;
create policy push_subscription_own on push_subscription for all
  using      (user_id = current_app_user_id())
  with check (user_id = current_app_user_id());

-- The directory: names and places, readable by every signed-in user, changed by admins.
do $$
declare t text;
begin
  foreach t in array array['region','center'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy %I on %I for select using (current_app_user_id() is not null)', t || '_read_all', t);
    execute format('create policy %I on %I for all using ((select is_admin())) with check ((select is_admin()))', t || '_admin_write', t);
  end loop;
end $$;

-- Import and sync bookkeeping. Rows can hold raw seeker details from every center, so admin only.
do $$
declare t text;
begin
  foreach t in array array['import_batch','import_row','eventbrite_org','eventbrite_event','rule_run'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy %I on %I for all using ((select is_admin())) with check ((select is_admin()))', t || '_admin', t);
  end loop;
end $$;

-- Policies wrap the helpers in (select ...) so PostgreSQL looks up the caller's access once per query,
-- not once per row; per-row calls take seconds on 30,000 seekers.
do $$
declare
  t text;
  scope text := 'center_id in (select visible_center_ids()) or (center_id is null and (select is_admin()))';
begin
  foreach t in array array['program','session','registration','attendance','remark','follow_up_task','testimonial','campaign'] loop
    execute format('alter policy %I on %I using (%s) with check (%s)', t || '_center_scope', t, scope, scope);
  end loop;
end $$;
alter policy seeker_center_scope on seeker
  using      (home_center_id in (select visible_center_ids()) or (home_center_id is null and (select is_admin())))
  with check (home_center_id in (select visible_center_ids()) or (home_center_id is null and (select is_admin())));
alter policy message_scope on message
  using      (center_id in (select visible_center_ids()) or (center_id is null and (select is_admin())) or user_id = current_app_user_id())
  with check (center_id in (select visible_center_ids()) or (center_id is null and (select is_admin())) or user_id = current_app_user_id());
