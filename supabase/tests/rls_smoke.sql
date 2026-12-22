-- Run as app_test (inherits `authenticated`). Mirrors db/smoke_test.sql for the Supabase flavor.
\set ON_ERROR_STOP on
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000021', false);
  assert (select count(*) from seeker) = 1, 'FAIL: own-center coordinator cannot see seeker';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000022', false);
  assert (select count(*) from seeker) = 0, 'FAIL: other-center coordinator can see seeker';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000099', false);
  assert (select count(*) from seeker) = 1, 'FAIL: admin cannot see seeker';
  raise notice 'PASS: RLS scopes seekers by center under auth.uid()';
end $$;
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000022', false);
  begin
    insert into seeker (home_center_id, full_name, email, city, state, country_code, source)
      values ('00000000-0000-0000-0000-000000000011', 'Intruder', 'intruder@example.com', 'Arlington', 'VA', 'US', 'intake');
    raise exception 'FAIL: cross-center insert was accepted';
  exception when insufficient_privilege then
    raise notice 'PASS: cross-center insert rejected';
  end;
end $$;
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000021', false);
  begin
    insert into suppression (channel, address, reason) values ('email', 'blocked@example.com', 'unsubscribe');
    raise exception 'FAIL: coordinator could write to suppression';
  exception when insufficient_privilege then
    raise notice 'PASS: suppression is admin/webhook-only for writes';
  end;
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000099', false);
  insert into suppression (channel, address, reason) values ('email', 'asha@example.com', 'unsubscribe');
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000021', false);
  insert into message (seeker_id, center_id, channel, to_address, body_rendered)
    values ('00000000-0000-0000-0000-000000000031', '00000000-0000-0000-0000-000000000011', 'email', 'Asha@Example.com', 'hello');
  assert (select status from message where to_address = 'Asha@Example.com') = 'suppressed', 'FAIL: suppression trigger';
  raise notice 'PASS: suppression trigger under authenticated role';
end $$;
do $$
declare r jsonb;
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000021', false);
  r := intake_seeker('{"client_mutation_id":"00000000-0000-0000-0000-0000000000b1","center_id":"00000000-0000-0000-0000-000000000011",
                       "full_name":"Mira Example","email":"mira@example.com","city":"Arlington","state":"VA"}');
  assert r->>'outcome' = 'created', 'FAIL: intake under auth.uid(): ' || r::text;
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000022', false);
  r := intake_seeker('{"client_mutation_id":"00000000-0000-0000-0000-0000000000b2","center_id":"00000000-0000-0000-0000-000000000012",
                       "full_name":"Mira","email":"mira@example.com","city":"Fairfax","state":"VA"}');
  assert r->>'outcome' = 'matched_other_center' and r->>'seeker_id' is null, 'FAIL: other-center intake match: ' || r::text;
  raise notice 'PASS: intake under auth.uid() creates and hides other-center matches';
end $$;
do $$
declare r jsonb;
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000022', false);
  r := intake_seeker('{"client_mutation_id":"00000000-0000-0000-0000-0000000000b3","center_id":"00000000-0000-0000-0000-000000000012",
                       "full_name":"Mira Exampel","email":"mira.two@example.com","city":"Arlington","state":"VA"}');
  assert (r->>'possible_duplicates')::int = 0, 'FAIL: duplicate count revealed another center''s seeker: ' || r::text;
  assert not exists (select 1 from duplicate_candidate), 'FAIL: volunteer can see a cross-center duplicate pair';
  raise notice 'PASS: cross-center duplicate pairs are hidden under auth.uid()';
end $$;
do $$
declare v_prog uuid := '00000000-0000-0000-0000-000000000041'; v_s uuid; r jsonb;
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000099', false);
  insert into program (id, center_id, kind, name) values (v_prog, '00000000-0000-0000-0000-000000000011', 'weekly', 'Tuesday meditation');
  insert into registration (seeker_id, program_id, center_id, source)
    values ('00000000-0000-0000-0000-000000000031', v_prog, '00000000-0000-0000-0000-000000000011', 'import');
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000021', false);
  v_s := start_session(v_prog, current_date);
  r := mark_attendance(jsonb_build_object('client_mutation_id', '00000000-0000-0000-0000-0000000000c1', 'session_id', v_s,
         'seeker_id', '00000000-0000-0000-0000-000000000031', 'status', 'present'));
  assert r->>'outcome' = 'recorded', 'FAIL: mark_attendance under auth.uid(): ' || r::text;
  assert (select status from session_roster(v_s) where seeker_id = '00000000-0000-0000-0000-000000000031') = 'present',
    'FAIL: roster under auth.uid()';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000022', false);
  assert not exists (select 1 from session_roster(v_s)), 'FAIL: other center sees the roster under auth.uid()';
  raise notice 'PASS: sessions, marks and rosters under auth.uid() stay within the center';
end $$;
-- Nobody but an admin can grant, change or remove a role.
do $$
declare v_user uuid; n int;
begin
  foreach v_user in array array['00000000-0000-0000-0000-000000000023', '00000000-0000-0000-0000-000000000021']::uuid[] loop
    perform set_config('request.jwt.claim.sub', v_user::text, false);
    begin
      insert into role_assignment (user_id, role) values (v_user, 'admin');
      raise exception 'FAIL: % made themselves an admin', v_user;
    exception when insufficient_privilege then null;
    end;
    update role_assignment set role = 'admin', center_id = null;
    get diagnostics n = row_count;
    assert n = 0, 'FAIL: a non-admin changed a role';
    delete from role_assignment;
    get diagnostics n = row_count;
    assert n = 0, 'FAIL: a non-admin removed a role';
    assert not is_admin(), 'FAIL: a non-admin counts as admin';
  end loop;
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000023', false);
  assert (select count(*) from seeker) = 0, 'FAIL: a user without a role sees seekers';
  raise notice 'PASS: only an admin can grant, change or remove roles';
end $$;
do $$
declare n int;
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000022', false);
  assert (select count(*) from role_assignment) = 1, 'FAIL: a user must see exactly their own role';
  assert (select array_agg(email::text) from app_user) = array['vol2@example.com'], 'FAIL: a user must see only their own account';
  assert (select count(*) from center) = 2 and (select count(*) from region) = 1, 'FAIL: the center directory is not readable';
  assert not exists (select 1 from import_batch) and not exists (select 1 from import_row), 'FAIL: a volunteer can read import rows';
  assert not exists (select 1 from push_subscription), 'FAIL: a user can read someone else''s push subscription';
  update app_user set is_active = false;
  get diagnostics n = row_count;
  assert n = 0, 'FAIL: a volunteer changed an account';
  update center set name = 'Taken over';
  get diagnostics n = row_count;
  assert n = 0, 'FAIL: a volunteer changed a center';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000021', false);
  assert (select count(*) from push_subscription) = 1, 'FAIL: a user cannot read their own push subscription';
  perform set_config('request.jwt.claim.sub', '', false);
  assert not exists (select 1 from center) and not exists (select 1 from app_user), 'FAIL: rows visible without a user';
  raise notice 'PASS: accounts, import rows and push subscriptions are private; the directory is read-only';
end $$;
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000099', false);
  assert (select count(*) from import_row) = 1, 'FAIL: an admin cannot read import rows';
  insert into role_assignment (user_id, role, center_id) values
    ('00000000-0000-0000-0000-000000000023', 'instructor', '00000000-0000-0000-0000-000000000011');
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000023', false);
  assert (select count(*) from seeker where home_center_id = '00000000-0000-0000-0000-000000000011') > 0, 'FAIL: a role granted by an admin has no effect';
  raise notice 'PASS: an admin can grant a role';
end $$;
-- Catches the next table or function added without rules.
do $$
declare v text;
begin
  select string_agg(relname, ', ') into v from pg_class
   where relnamespace = 'public'::regnamespace and relkind in ('r', 'p') and not relrowsecurity;
  assert v is null, 'FAIL: tables without row-level security: ' || v;
  select string_agg(oid::regprocedure::text, ', ') into v from pg_proc
   where pronamespace = 'public'::regnamespace and prosecdef and prorettype <> 'trigger'::regtype
     and has_function_privilege('anon', oid, 'execute');
  assert v is null, 'FAIL: owner-rights functions open to anonymous callers: ' || v;
  select string_agg(relname, ', ') into v from pg_class
   where relnamespace = 'public'::regnamespace and relkind in ('r', 'p', 'v', 'm')
     and has_table_privilege('anon', oid, 'select, insert, update, delete');
  assert v is null, 'FAIL: open to anonymous callers: ' || v;
  raise notice 'PASS: every table has row-level security and nothing is open to anonymous callers';
end $$;
