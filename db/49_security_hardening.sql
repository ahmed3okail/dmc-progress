-- 49: hardening from the 2026-12-12 security scan (second pass, after db/48).
-- Run in Supabase SQL Editor after db/48. Safe to run twice. Only item 0 changes behaviour (it fixes a bug); 1-3 are extra locks.
--  1. Signed-out visitors (role anon) lose every table / view / sequence grant in public except
--     SELECT on plans (the public pricing page). RLS already blocked them; this is a second lock
--     in case a policy is ever written too wide. RPCs the public pages call keep their own grants
--     (request_trial, request_password_reset, reset_password_token).
--     New tables created later by postgres don't get anon grants either.
--  2. progress_updates: the INSERT / UPDATE policies were `true` (only the workflow trigger guarded them).
--     Now the row's activity must also be in a project the user can see. The trigger still does
--     the workflow checks; admin behaviour is unchanged (corrections, demo load, sync).
--  3. private.att_ok / clean_text / login_email get a fixed search_path (linter warning 0011).
--  0. BUG FIX found during the scan: enforce_update_workflow read the `require_cm` setting of ALL companies
--     (one row per company since db/38). With 2+ companies every update by a site engineer, CM or planner
--     failed with "more than one row returned by a subquery" (admin too: the read is in DECLARE, before the
--     admin shortcut). Now it reads the user's own company only.
-- Not SQL (Ahmed does it in the dashboard): Authentication > Password security > leaked password protection = on.

begin;

-- ---------------------------------------------------------------- 0. require_cm per company
do $$
declare d text := pg_get_functiondef('public.enforce_update_workflow()'::regprocedure);
        o text := 'from app_settings where key=''require_cm'')';
        n text := 'from app_settings where key=''require_cm'' and company_id = app_company())';
begin
  if position(o in d) > 0 then execute replace(d, o, n); end if;
end $$;

-- ---------------------------------------------------------------- 1. anon: no table rights except plans
revoke all on all tables    in schema public from anon;
revoke all on all sequences in schema public from anon;
grant select on public.plans to anon;

alter default privileges for role postgres in schema public revoke all on tables    from anon;
alter default privileges for role postgres in schema public revoke all on sequences from anon;

-- ---------------------------------------------------------------- 2. progress_updates: project scope
drop policy if exists p_pu_insert on public.progress_updates;
create policy p_pu_insert on public.progress_updates for insert to authenticated
  with check (exists (select 1 from public.activities a
                       where a.id = progress_updates.activity_id and public.can_see_project(a.project_id)));

drop policy if exists p_pu_update on public.progress_updates;
create policy p_pu_update on public.progress_updates for update to authenticated
  using      (exists (select 1 from public.activities a
                       where a.id = progress_updates.activity_id and public.can_see_project(a.project_id)))
  with check (exists (select 1 from public.activities a
                       where a.id = progress_updates.activity_id and public.can_see_project(a.project_id)));

-- ---------------------------------------------------------------- 3. fixed search_path
alter function private.att_ok(text, uuid)      set search_path = '';
alter function private.clean_text(text, integer) set search_path = '';
alter function private.login_email(text)       set search_path = '';

commit;
