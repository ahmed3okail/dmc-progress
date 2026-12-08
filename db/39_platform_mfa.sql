-- 39: platform account needs a second factor (6-digit code from an authenticator app)
-- Ahmed 2026-12-08: "the platform account is not safe with a password only" and
-- "the platform opens only from the platform account, not from any other account, even the admin".
-- After this file every platform power (platform_* RPCs, seeing other companies, skipping plan limits,
-- setting passwords as platform admin) needs a session at AAL2 = password + verified TOTP code.
-- A platform admin signed in with the password only is treated like a normal user of their own company.
-- Run once in the SQL Editor of the v2 TEST project. Safe to re-run.
--
-- Lost phone? Remove the factor, then sign in and set up a new one:
--   delete from auth.mfa_factors where user_id = (select id from auth.users where email = 'owner@injaz.local');

begin;

-- only accounts of the platform company `injaz` can be platform admins (Admin of DME is removed)
delete from private.platform_admins a
 where not exists (select 1 from public.profiles p join public.companies c on c.id = p.company_id
                    where p.id = a.user_id and c.code = 'injaz');

-- platform admin listed, whatever the session strength (used only to show the "enter your code" screen)
create or replace function public.is_platform_member() returns boolean
  language sql stable security definer set search_path = public, private
as $$ select auth.uid() is not null and exists (select 1 from private.platform_admins a join public.profiles p on p.id = a.user_id
                     join public.companies c on c.id = p.company_id
                    where a.user_id = auth.uid() and c.code = 'injaz') $$;

-- platform powers: listed AND signed in with the second factor
create or replace function public.is_platform_admin() returns boolean
  language sql stable security definer set search_path = public, private
as $$ select auth.uid() is not null
         and coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
         and exists (select 1 from private.platform_admins a join public.profiles p on p.id = a.user_id
                     join public.companies c on c.id = p.company_id
                    where a.user_id = auth.uid() and c.code = 'injaz') $$;

-- my_company also tells the app whether the user is a platform member who still needs the code
create or replace function public.my_company() returns jsonb
 language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'id', c.id, 'code', c.code, 'name', c.name, 'name_ar', c.name_ar, 'status', c.status,
    'is_owner', c.owner_id = auth.uid(),
    'platform_admin', public.is_platform_admin(),
    'platform_member', public.is_platform_member(),
    'plan', p.code, 'plan_name', p.name, 'plan_name_ar', p.name_ar, 'features', p.features,
    'max_users', p.max_users, 'max_projects', p.max_projects, 'max_activities', p.max_activities,
    'sub_status', s.status, 'ends_at', s.ends_at, 'grace_days', s.grace_days,
    'writable', public.company_writable(c.id),
    'users', (select count(*) from profiles x where x.company_id = c.id and x.active and (x.role <> 'site' or x.discipline is not null)),
    'projects', (select count(*) from projects x where x.company_id = c.id),
    'activities', (select count(*) from activities x where x.company_id = c.id))
  from companies c left join subscriptions s on s.company_id = c.id left join plans p on p.code = s.plan
  where c.id = public.app_company()
$$;

revoke all on function public.is_platform_member() from public, anon;
grant execute on function public.is_platform_member() to authenticated;
revoke all on function public.my_company() from public, anon;
grant execute on function public.my_company() to authenticated;

commit;
