-- 38: multi-company (tenants) + subscriptions (Ahmed 2026-12-08: "كل شركة لوحدها" + subscriptions).
-- One shared database. Every business row carries company_id; RESTRICTIVE policies make sure a user only ever
-- sees and writes rows of their own company (on top of all existing role policies, which stay unchanged).
-- Existing data becomes company #1 "DME" (code 'dmc', so logins username@dmc.local keep working).
-- New companies log in as username@<company code>.local.
-- Subscriptions: plans (limits + features), one subscription per company, manual payments log
-- (Ahmed chose: manual first, Paymob later -> provider/provider_ref columns are ready for it).
-- Expired / cancelled / suspended company = read-only (no inserts/updates/deletes on business tables).
-- Platform admin (Ahmed) manages companies + subscriptions through platform_* RPCs only; RLS never lets the
-- platform admin's normal app session see other companies' data (so the app UI never mixes companies).
-- Apply on the v2 TEST DB first. Re-runnable.

begin;

-- ---------------------------------------------------------------- 1. tables
create table if not exists public.plans (
  code text primary key check (code ~ '^[a-z0-9_-]{2,30}$'),
  name text not null,
  name_ar text,
  price_month numeric(12,2),
  currency text not null default 'EGP',
  max_users int,          -- users with access (null = unlimited)
  max_projects int,
  max_activities int,
  features jsonb not null default '{}'::jsonb,   -- {"assistant":bool,"p6":bool,"qc":bool}
  active boolean not null default true,
  sort int not null default 0
);
insert into public.plans(code, name, name_ar, price_month, max_users, max_projects, max_activities, features, sort) values
  ('trial',      'Trial',      'تجربة',     0,    10,   1,  2000, '{"assistant":true,"p6":true,"qc":true}',  0),
  ('basic',      'Basic',      'أساسية',    null, 25,   3, 10000, '{"assistant":false,"p6":false,"qc":true}', 1),
  ('pro',        'Pro',        'احترافية',  null, 100, 15, 50000, '{"assistant":true,"p6":true,"qc":true}',  2),
  ('enterprise', 'Enterprise', 'مؤسسات',    null, null, null, null, '{"assistant":true,"p6":true,"qc":true}', 3)
on conflict (code) do nothing;

create table if not exists public.companies (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[a-z0-9][a-z0-9-]{1,29}$'),
  name text not null,
  name_ar text,
  status text not null default 'active' check (status in ('active','suspended')),
  owner_id uuid references auth.users(id) on delete set null,   -- may reset passwords of the company's users
  created_at timestamptz not null default now()
);

create table if not exists public.subscriptions (
  company_id uuid primary key references public.companies(id) on delete cascade,
  plan text not null references public.plans(code),
  status text not null default 'trial' check (status in ('trial','active','past_due','cancelled')),
  started_at date not null default current_date,
  ends_at date,                          -- null = open-ended
  grace_days int not null default 7 check (grace_days between 0 and 60),
  provider text not null default 'manual' check (provider in ('manual','paymob')),
  provider_ref text,
  note text,
  updated_at timestamptz not null default now(),
  updated_by uuid
);

create table if not exists public.subscription_payments (
  id bigserial primary key,
  company_id uuid not null references public.companies(id) on delete cascade,
  amount numeric(12,2),
  currency text not null default 'EGP',
  paid_at date not null default current_date,
  period_to date,
  method text,            -- bank / cash / cheque / paymob
  reference text,
  note text,
  created_by uuid,
  created_at timestamptz not null default now()
);

create schema if not exists private;
create table if not exists private.platform_admins(
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now());
revoke all on private.platform_admins from public, anon, authenticated;

alter table private.signup_allow add column if not exists company_id uuid references public.companies(id) on delete cascade;
alter table private.signup_allow add column if not exists role text;

-- company #1 = existing DME data; Ahmed's Admin = owner + platform admin
insert into public.companies(code, name, name_ar)
  values ('dmc', 'DME (DMC-CURVE)', 'DME (DMC-CURVE)') on conflict (code) do nothing;
update public.companies set owner_id = (select id from auth.users where email = 'admin@dmc.local')
  where code = 'dmc' and owner_id is null;
insert into public.subscriptions(company_id, plan, status, ends_at, note)
  select id, 'enterprise', 'active', null, 'First company (existing data)' from public.companies where code = 'dmc'
  on conflict (company_id) do nothing;
insert into private.platform_admins(user_id)
  select id from auth.users where email = 'admin@dmc.local' on conflict do nothing;

-- ---------------------------------------------------------------- 2. helpers
create or replace function public.is_platform_admin() returns boolean
  language sql stable security definer set search_path = public, private
as $$ select auth.uid() is not null and exists (select 1 from private.platform_admins where user_id = auth.uid()) $$;

-- a company can write while it is active and its subscription is not cancelled and not past end + grace
create or replace function public.company_writable(c uuid) returns boolean
  language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.companies co join public.subscriptions s on s.company_id = co.id
                 where co.id = c and co.status = 'active' and s.status <> 'cancelled'
                   and (s.ends_at is null or s.ends_at + s.grace_days >= current_date))
$$;

-- ---------------------------------------------------------------- 3. company_id on every business table
do $$
declare t text; dme uuid := (select id from public.companies where code = 'dmc');
begin
  foreach t in array array['profiles','projects','activities','progress_updates','project_members','project_locations',
                           'inspection_requests','weekly_reports','notifications','chat_messages','app_settings',
                           'audit_log','schedule_imports'] loop
    execute format('alter table public.%I add column if not exists company_id uuid references public.companies(id) on delete cascade', t);
    execute format('alter table public.%I disable trigger user', t);
    execute format('update public.%I set company_id = %L where company_id is null', t, dme);
    execute format('alter table public.%I enable trigger user', t);
    execute format('create index if not exists %I on public.%I(company_id)', t || '_company_idx', t);
    if t not in ('profiles','audit_log') then
      execute format('alter table public.%I alter column company_id set not null', t);
    end if;
  end loop;
end $$;

-- the signed-in user's company (needs profiles.company_id, so defined after the column exists)
create or replace function public.app_company() returns uuid
  language sql stable security definer set search_path = public
as $$ select company_id from public.profiles where id = auth.uid() $$;

-- project code unique per company (not globally); settings key per company
alter table public.projects drop constraint if exists projects_code_key;
create unique index if not exists projects_company_code_key on public.projects(company_id, code);
alter table public.app_settings drop constraint if exists app_settings_pkey;
alter table public.app_settings add constraint app_settings_pkey primary key (company_id, key);

-- fill company_id on insert, keep it fixed on update, and refuse links to another company's rows
create or replace function public.set_company_id() returns trigger
  language plpgsql security definer set search_path = public
as $$
declare v jsonb := to_jsonb(new); pc uuid;
begin
  if tg_op = 'UPDATE' then
    if new.company_id is distinct from old.company_id and not public.is_platform_admin() then
      new.company_id := old.company_id;
    end if;
    return new;
  end if;
  if new.company_id is null and tg_table_name = 'audit_log' then
    new.company_id := coalesce((v->'new_row'->>'company_id')::uuid, (v->'old_row'->>'company_id')::uuid, public.app_company());
    return new;
  end if;
  if new.company_id is null then new.company_id := public.app_company(); end if;
  -- parent row decides when there is no signed-in user (cron, service role)
  if v ? 'project_id' and v->>'project_id' is not null then
    select company_id into pc from public.projects where id = v->>'project_id';
  elsif v ? 'activity_id' and v->>'activity_id' is not null then
    select company_id into pc from public.activities where id = v->>'activity_id';
  end if;
  if new.company_id is null then new.company_id := pc; end if;
  if pc is not null and pc is distinct from new.company_id then
    raise exception 'This row belongs to another company';
  end if;
  return new;
end $$;
revoke all on function public.set_company_id() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['projects','activities','progress_updates','project_members','project_locations',
                           'inspection_requests','weekly_reports','notifications','chat_messages','app_settings',
                           'audit_log','schedule_imports','profiles'] loop
    execute format('drop trigger if exists a_company_id on public.%I', t);
    execute format('create trigger a_company_id before insert or update on public.%I for each row execute function public.set_company_id()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------- 4. isolation + read-only when expired
do $$
declare t text;
begin
  foreach t in array array['projects','activities','progress_updates','project_members','project_locations',
                           'inspection_requests','weekly_reports','notifications','chat_messages','app_settings',
                           'audit_log','schedule_imports'] loop
    execute format('drop policy if exists co_iso on public.%I', t);
    execute format('create policy co_iso on public.%I as restrictive for all to authenticated
                      using (company_id = public.app_company()) with check (company_id = public.app_company())', t);
  end loop;
  foreach t in array array['projects','activities','progress_updates','project_members','project_locations',
                           'inspection_requests','weekly_reports','notifications','chat_messages','schedule_imports'] loop
    execute format('drop policy if exists co_sub_ins on public.%I', t);
    execute format('drop policy if exists co_sub_upd on public.%I', t);
    execute format('drop policy if exists co_sub_del on public.%I', t);
    execute format('create policy co_sub_ins on public.%I as restrictive for insert to authenticated with check (public.company_writable(company_id))', t);
    execute format('create policy co_sub_upd on public.%I as restrictive for update to authenticated using (public.company_writable(company_id))', t);
    execute format('create policy co_sub_del on public.%I as restrictive for delete to authenticated using (public.company_writable(company_id))', t);
  end loop;
end $$;
drop policy if exists co_iso on public.profiles;
create policy co_iso on public.profiles as restrictive for all to authenticated
  using (id = auth.uid() or company_id = public.app_company())
  with check (id = auth.uid() or company_id = public.app_company());

alter table public.plans enable row level security;
alter table public.companies enable row level security;
alter table public.subscriptions enable row level security;
alter table public.subscription_payments enable row level security;
drop policy if exists plans_read on public.plans;
create policy plans_read on public.plans for select to authenticated using (true);
drop policy if exists companies_read on public.companies;
create policy companies_read on public.companies for select to authenticated using (id = public.app_company() or public.is_platform_admin());
drop policy if exists subs_read on public.subscriptions;
create policy subs_read on public.subscriptions for select to authenticated using (company_id = public.app_company());
drop policy if exists pay_read on public.subscription_payments;
create policy pay_read on public.subscription_payments for select to authenticated
  using (company_id = public.app_company() and public.app_role() = 'admin');
revoke insert, update, delete on public.plans, public.companies, public.subscriptions, public.subscription_payments from anon, authenticated;
revoke all on public.plans, public.companies, public.subscriptions, public.subscription_payments from anon;

-- ---------------------------------------------------------------- 5. plan limits
create or replace function public.plan_of(c uuid) returns public.plans
  language sql stable security definer set search_path = public
as $$ select p.* from public.subscriptions s join public.plans p on p.code = s.plan where s.company_id = c $$;

create or replace function public.enforce_plan_rows() returns trigger
  language plpgsql security definer set search_path = public
as $$
declare r record; pl public.plans; n int; lim int;
begin
  if auth.uid() is null or public.is_platform_admin() then return null; end if;
  for r in select distinct company_id from new_rows loop
    pl := public.plan_of(r.company_id);
    lim := case tg_table_name when 'projects' then pl.max_projects else pl.max_activities end;
    if lim is null then continue; end if;
    execute format('select count(*) from public.%I where company_id = $1', tg_table_name) into n using r.company_id;
    if n > lim then
      raise exception 'PLAN_LIMIT:%:%', tg_table_name, lim using hint = 'Upgrade the subscription plan';
    end if;
  end loop;
  return null;
end $$;
revoke all on function public.enforce_plan_rows() from public, anon, authenticated;
drop trigger if exists z_plan_limit on public.projects;
create trigger z_plan_limit after insert on public.projects referencing new table as new_rows
  for each statement execute function public.enforce_plan_rows();
drop trigger if exists z_plan_limit on public.activities;
create trigger z_plan_limit after insert on public.activities referencing new table as new_rows
  for each statement execute function public.enforce_plan_rows();

create or replace function public.enforce_plan_users() returns trigger
  language plpgsql security definer set search_path = public
as $$
declare lim int; n int;
begin
  if new.company_id is null or not (new.active and (new.role <> 'site' or new.discipline is not null)) then return new; end if;
  if tg_op = 'UPDATE' and old.active and (old.role <> 'site' or old.discipline is not null) then return new; end if;
  if public.is_platform_admin() then return new; end if;
  lim := (public.plan_of(new.company_id)).max_users;
  if lim is null then return new; end if;
  select count(*) into n from public.profiles p
   where p.company_id = new.company_id and p.id <> new.id and p.active and (p.role <> 'site' or p.discipline is not null);
  if n >= lim then raise exception 'PLAN_LIMIT:users:%', lim using hint = 'Upgrade the subscription plan'; end if;
  return new;
end $$;
revoke all on function public.enforce_plan_users() from public, anon, authenticated;
drop trigger if exists b_plan_users on public.profiles;
create trigger b_plan_users before insert or update on public.profiles for each row execute function public.enforce_plan_users();

-- ---------------------------------------------------------------- 6. existing functions made company-aware
create or replace function public.can_see_project(p text) returns boolean
  language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.projects pr where pr.id = p and pr.company_id = public.app_company())
     and (public.app_role() in ('admin','planner','pm')
          or exists (select 1 from public.project_members m where m.project_id = p and m.user_id = auth.uid()))
$$;

create or replace function public.chat_directory()
 returns table(id uuid, full_name text, role text, discipline text)
 language sql stable security definer set search_path = public
as $$
  select p.id, p.full_name, p.role::text, p.discipline::text
  from public.profiles p
  where coalesce(p.active, true) and app_has_access() and p.company_id = public.app_company()
  order by p.full_name;
$$;

-- sign-up: the allow row carries company + role (set by the company admin or the platform admin)
create or replace function public.admin_allow_signup(p_email text)
 returns void language plpgsql security definer set search_path = public, private
as $$
begin
  if app_role() is distinct from 'admin' then raise exception 'Only the administrator can create accounts'; end if;
  insert into private.signup_allow(email, created_by, expires_at, company_id, role)
    values (lower(trim(p_email)), auth.uid(), now() + interval '10 minutes', public.app_company(), null)
    on conflict (email) do update set created_by = excluded.created_by, expires_at = excluded.expires_at,
                                      company_id = excluded.company_id, role = excluded.role;
end $$;

create or replace function public.auto_confirm_signup()
 returns trigger language plpgsql security definer set search_path = public, private, auth
as $$
declare a record;
begin
  delete from private.signup_allow where email = lower(new.email) and expires_at > now() returning * into a;
  if a.email is null then
    raise exception 'Sign-up is disabled. Ask the administrator to create your account.';
  end if;
  new.raw_app_meta_data := coalesce(new.raw_app_meta_data, '{}'::jsonb)
    || jsonb_strip_nulls(jsonb_build_object('company_id', a.company_id, 'invite_role', a.role));
  if new.email_confirmed_at is null then new.email_confirmed_at := now(); end if;
  return new;
end $$;

create or replace function public.handle_new_user()
 returns trigger language plpgsql security definer set search_path = public
as $$
declare c uuid := nullif(new.raw_app_meta_data->>'company_id', '')::uuid;
        r text := new.raw_app_meta_data->>'invite_role';
begin
  insert into profiles(id, full_name, email, company_id)
    values (new.id, coalesce(new.raw_user_meta_data->>'full_name', new.email), new.email, c)
  on conflict (id) do update set email = excluded.email;
  if r = 'admin' and c is not null then
    update profiles set role = 'admin' where id = new.id;
    update companies set owner_id = new.id where id = c and owner_id is null;
  end if;
  return new;
end $$;

create or replace function public.admin_confirm_user(p_user uuid)
 returns void language plpgsql security definer set search_path = public, auth
as $$
begin
  if app_role() is distinct from 'admin' then raise exception 'Only the administrator can confirm accounts'; end if;
  if not exists (select 1 from public.profiles where id = p_user and company_id = public.app_company()) then
    raise exception 'User not found';
  end if;
  update auth.users set email_confirmed_at = coalesce(email_confirmed_at, now()) where id = p_user;
  insert into audit_log(table_name, row_id, action, actor, new_row)
    values ('auth.users', p_user::text, 'CONFIRM', auth.uid(), jsonb_build_object('email', (select email from auth.users where id = p_user)));
end $$;

-- passwords: the company owner (for DME = Admin, same as db/18) or the platform admin
create or replace function public.admin_set_password(p_user uuid, p_password text)
 returns void language plpgsql security definer set search_path = public, extensions, auth
as $$
declare tc uuid := (select company_id from public.profiles where id = p_user);
begin
  if not (public.is_platform_admin()
          or (app_role() = 'admin' and tc = public.app_company()
              and exists (select 1 from public.companies where id = tc and owner_id = auth.uid()))) then
    raise exception 'Only the primary administrator can reset passwords';
  end if;
  if p_password is null or length(p_password) < 10 then
    raise exception 'Password must be at least 10 characters';
  end if;
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at = now()
   where id = p_user;
  if not found then raise exception 'User not found'; end if;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('profiles', p_user::text, 'PASSWORD', null,
          jsonb_build_object('id', p_user, 'full_name', (select full_name from public.profiles where id = p_user)), tc);
end $$;

create or replace function public.admin_delete_project(p_id text, p_code text, p_batch integer default 1500)
 returns integer language plpgsql security definer set search_path = public
as $$
declare v_code text; v_left int; v_co uuid := public.app_company();
begin
  if app_role() is distinct from 'admin' then raise exception 'Admins only'; end if;
  if not public.company_writable(v_co) then raise exception 'Subscription is not active'; end if;
  select code into v_code from public.projects where id = p_id and company_id = v_co;
  if not found then return 0; end if;
  if lower(regexp_replace(coalesce(v_code,''),'\s','','g')) is distinct from lower(regexp_replace(coalesce(p_code,''),'\s','','g')) then
    raise exception 'Project code does not match';
  end if;
  delete from public.activities
   where id in (select id from public.activities where project_id = p_id limit greatest(1, least(p_batch, 3000)));
  select count(*) into v_left from public.activities where project_id = p_id;
  if v_left > 0 then return v_left; end if;
  delete from public.app_settings where company_id = v_co and key = 'p6map:' || v_code;
  delete from public.projects where id = p_id;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('projects', p_id, 'DELETE_PROJECT', jsonb_build_object('id', p_id, 'code', v_code), null, v_co);
  return 0;
end $$;

create or replace function public.admin_activity(p_limit integer default 300, p_demo boolean default false)
 returns table(at timestamptz, user_id uuid, who text, role text, kind text, tbl text, row_id text, old_row jsonb, new_row jsonb)
 language plpgsql stable security definer set search_path = public
as $$
declare v_co uuid := public.app_company();
begin
  if app_role() is distinct from 'admin' then raise exception 'Admins only'; end if;
  return query
  select * from (
    select l.at, l.user_id, p.full_name, p.role::text, 'login'::text, null::text, null::text, null::jsonb, jsonb_build_object('ua', l.ua)
    from login_log l join profiles p on p.id = l.user_id and p.company_id = v_co
    union all
    select a.at, a.actor, p.full_name, p.role::text, lower(a.action), a.table_name, a.row_id,
           a.old_row - 'photos' - 'log' - 'html' - 'image',
           a.new_row - 'photos' - 'log' - 'html' - 'image'
    from audit_log a left join profiles p on p.id = a.actor
    where a.company_id = v_co
      and (p_demo or not (coalesce(a.new_row, a.old_row)->>'source' = 'demo' or coalesce((coalesce(a.new_row, a.old_row)->>'is_demo')::boolean, false)
                          or a.row_id like 'R_seed%'))
  ) x order by 1 desc limit greatest(1, least(p_limit, 2000));
end $$;

-- weekly cut-off per company
create or replace function public.cutoff_due_co(p_company uuid, p_today date)
 returns table(activity_id text, discipline text, project_id text, cycle_start date, cutoff date)
 language sql stable security definer set search_path = public
as $$
  with s as (
    select coalesce((select (value)::text::int from app_settings where company_id = p_company and key = 'cutoff_dow'), 4) as dow
  ), c as (
    select p_today + ((s.dow - extract(dow from p_today)::int + 7) % 7) as cutoff from s
  )
  select v.id, v.discipline::text, v.project_id, c.cutoff - 6, c.cutoff
  from v_activity_progress v join activities a on a.id = v.id and a.company_id = p_company, c
  where v.planned_start <= c.cutoff and v.approved_pct < 100
    and not exists (
      select 1 from progress_updates u
      where u.activity_id = v.id and u.status in ('submitted','endorsed','approved')
        and coalesce(u.submitted_at, u.created_at)::date >= c.cutoff - 6);
$$;
revoke all on function public.cutoff_due_co(uuid, date) from public, anon, authenticated;

create or replace function public.cutoff_due(p_today date default ((now() at time zone 'Asia/Riyadh'))::date)
 returns table(activity_id text, discipline text, project_id text, cycle_start date, cutoff date)
 language sql stable security definer set search_path = public
as $$ select * from public.cutoff_due_co(public.app_company(), p_today) $$;

create or replace function public.send_cutoff_reminders() returns integer
 language plpgsql security definer set search_path = public
as $$
declare today date := (now() at time zone 'Asia/Riyadh')::date; dow int; kind text; n int := 0; r record; co record;
begin
  for co in select c.id, c.code from companies c where public.company_writable(c.id) loop
    dow := coalesce((select (value)::text::int from app_settings where company_id = co.id and key = 'cutoff_dow'), 4);
    if extract(dow from today)::int = dow then kind := 'day';
    elsif extract(dow from today + 1)::int = dow then kind := 'eve';
    else continue; end if;
    for r in select discipline, array_agg(activity_id order by activity_id) ids, min(cutoff) cutoff
             from public.cutoff_due_co(co.id, today) group by discipline loop
      insert into public.notifications (id, company_id, to_discipline, from_role, type, activity_ids, note, done, created_at)
      values ('RC' || to_char(today, 'YYYYMMDD') || kind || r.discipline || case when co.code = 'dmc' then '' else '_' || co.code end,
              co.id, r.discipline::discipline, 'PL', 'missing', r.ids,
              case when kind = 'eve'
                   then 'تذكير: آخر يوم لتحديث الأنشطة بكرة ' || r.cutoff || ' — ' || array_length(r.ids, 1) || ' نشاط محتاج تحديث'
                   else 'النهارده يوم القفل ' || r.cutoff || ' — ' || array_length(r.ids, 1) || ' نشاط لسه محتاج تحديث' end,
              false, now())
      on conflict (id) do nothing;
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------- 7. the app: my company + subscription
create or replace function public.my_company() returns jsonb
 language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'id', c.id, 'code', c.code, 'name', c.name, 'name_ar', c.name_ar, 'status', c.status,
    'is_owner', c.owner_id = auth.uid(),
    'platform_admin', public.is_platform_admin(),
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

-- ---------------------------------------------------------------- 8. platform admin (Ahmed)
create or replace function public.platform_companies()
 returns table(id uuid, code text, name text, name_ar text, status text, owner_email text, plan text,
               sub_status text, started_at date, ends_at date, grace_days int, writable boolean, note text,
               users bigint, projects bigint, activities bigint, last_login timestamptz, created_at timestamptz)
 language plpgsql stable security definer set search_path = public, auth
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query
  select c.id, c.code, c.name, c.name_ar, c.status, (select email::text from auth.users u where u.id = c.owner_id),
         s.plan, s.status, s.started_at, s.ends_at, s.grace_days, public.company_writable(c.id), s.note,
         (select count(*) from profiles x where x.company_id = c.id and x.active and (x.role <> 'site' or x.discipline is not null)),
         (select count(*) from projects x where x.company_id = c.id),
         (select count(*) from activities x where x.company_id = c.id),
         (select max(l.at) from login_log l join profiles x on x.id = l.user_id where x.company_id = c.id),
         c.created_at
  from companies c left join subscriptions s on s.company_id = c.id
  order by c.created_at;
end $$;

-- create (p_id null) or edit a company; a new company starts on a 14-day trial with default settings
create or replace function public.platform_save_company(p_id uuid, p_code text, p_name text, p_name_ar text default null,
                                                       p_status text default 'active')
 returns uuid language plpgsql security definer set search_path = public
as $$
declare v uuid;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if p_id is null then
    insert into companies(code, name, name_ar, status)
      values (lower(trim(p_code)), trim(p_name), nullif(trim(p_name_ar), ''), coalesce(p_status, 'active'))
      returning id into v;
    insert into subscriptions(company_id, plan, status, ends_at, updated_by)
      values (v, 'trial', 'trial', current_date + 14, auth.uid());
    insert into app_settings(company_id, key, value) values
      (v, 'cutoff_dow', '4'::jsonb), (v, 'require_cm', 'true'::jsonb),
      (v, 'stale_days', '7'::jsonb), (v, 'delay_threshold', '10'::jsonb);
  else
    update companies set name = trim(p_name), name_ar = nullif(trim(p_name_ar), ''), status = coalesce(p_status, status)
      where id = p_id returning id into v;
    if v is null then raise exception 'Company not found'; end if;
  end if;
  insert into audit_log(table_name, row_id, action, actor, new_row, company_id)
    values ('companies', v::text, case when p_id is null then 'INSERT' else 'UPDATE' end, auth.uid(),
            (select to_jsonb(c) from companies c where c.id = v), v);
  return v;
end $$;

create or replace function public.platform_set_subscription(p_company uuid, p_plan text, p_status text, p_ends_at date,
                                                           p_note text default null, p_grace int default null)
 returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  insert into subscriptions(company_id, plan, status, ends_at, note, grace_days, updated_at, updated_by)
    values (p_company, p_plan, p_status, p_ends_at, p_note, coalesce(p_grace, 7), now(), auth.uid())
  on conflict (company_id) do update set plan = excluded.plan, status = excluded.status, ends_at = excluded.ends_at,
    note = coalesce(excluded.note, subscriptions.note), grace_days = coalesce(p_grace, subscriptions.grace_days),
    updated_at = now(), updated_by = auth.uid();
  insert into audit_log(table_name, row_id, action, actor, new_row, company_id)
    values ('subscriptions', p_company::text, 'UPDATE', auth.uid(),
            (select to_jsonb(s) from subscriptions s where s.company_id = p_company), p_company);
end $$;

-- record a manual payment; extends the subscription to p_period_to and makes it active
create or replace function public.platform_add_payment(p_company uuid, p_amount numeric, p_period_to date,
                                                      p_method text default 'bank', p_reference text default null,
                                                      p_note text default null, p_paid_at date default current_date)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare v bigint;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  insert into subscription_payments(company_id, amount, paid_at, period_to, method, reference, note, created_by)
    values (p_company, p_amount, coalesce(p_paid_at, current_date), p_period_to, p_method, p_reference, p_note, auth.uid())
    returning id into v;
  if p_period_to is not null then
    update subscriptions set ends_at = greatest(coalesce(ends_at, p_period_to), p_period_to),
           status = 'active', updated_at = now(), updated_by = auth.uid()
     where company_id = p_company;
  end if;
  return v;
end $$;

create or replace function public.platform_payments(p_company uuid)
 returns setof public.subscription_payments language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query select * from subscription_payments where company_id = p_company order by paid_at desc, id desc;
end $$;

-- allow the first admin of a company to be created (then the app signs them up, like "Add user")
create or replace function public.platform_allow_admin(p_company uuid, p_email text)
 returns void language plpgsql security definer set search_path = public, private
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if not exists (select 1 from companies where id = p_company) then raise exception 'Company not found'; end if;
  insert into private.signup_allow(email, created_by, expires_at, company_id, role)
    values (lower(trim(p_email)), auth.uid(), now() + interval '10 minutes', p_company, 'admin')
    on conflict (email) do update set created_by = excluded.created_by, expires_at = excluded.expires_at,
                                      company_id = excluded.company_id, role = excluded.role;
end $$;

create or replace function public.platform_save_plan(p_code text, p_name text, p_name_ar text, p_price numeric,
                                                    p_users int, p_projects int, p_activities int, p_features jsonb,
                                                    p_active boolean default true)
 returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  insert into plans(code, name, name_ar, price_month, max_users, max_projects, max_activities, features, active)
    values (lower(trim(p_code)), p_name, p_name_ar, p_price, p_users, p_projects, p_activities, coalesce(p_features, '{}'::jsonb), coalesce(p_active, true))
  on conflict (code) do update set name = excluded.name, name_ar = excluded.name_ar, price_month = excluded.price_month,
    max_users = excluded.max_users, max_projects = excluded.max_projects, max_activities = excluded.max_activities,
    features = excluded.features, active = excluded.active;
end $$;

-- ---------------------------------------------------------------- 9. grants
do $$
declare f text;
begin
  foreach f in array array['public.app_company()','public.is_platform_admin()','public.company_writable(uuid)',
                           'public.plan_of(uuid)','public.my_company()','public.platform_companies()',
                           'public.platform_save_company(uuid,text,text,text,text)',
                           'public.platform_set_subscription(uuid,text,text,date,text,integer)',
                           'public.platform_add_payment(uuid,numeric,date,text,text,text,date)',
                           'public.platform_payments(uuid)','public.platform_allow_admin(uuid,text)',
                           'public.platform_save_plan(text,text,text,numeric,integer,integer,integer,jsonb,boolean)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
grant select on public.plans, public.companies, public.subscriptions, public.subscription_payments to authenticated;

commit;
