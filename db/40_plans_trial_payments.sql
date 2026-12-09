-- 40_plans_trial_payments.sql — subscription plans as agreed with Ahmed (2026-12-09)
--
-- Plans (EGP, before 14% VAT; yearly = 10 months):
--   basic      5 users ·  1 project ·  2,000 activities · workflow + dashboard          3,500 / month
--   advanced  25 users ·  3 projects · 10,000 activities · + weekly PDF report           8,500 / month
--   pro      100 users · 15 projects · 50,000 activities · + P6 files + QC              18,000 / month
--   enterprise no limits · everything + training + support                     from 35,000 / month
-- Fateen (AI assistant) is off in every plan for now (features.assistant = false).
-- The free 14-day trial is on Basic only: a new company starts on plan basic, status trial.
-- Higher-plan features are shown locked in the app and refused by the database:
--   weekly_reports insert needs features.report, inspection_requests insert needs features.qc,
--   assistant_take needs features.assistant. (P6 import is a browser feature; the app locks it.)
-- New: trial requests from the public pricing page (request_trial, open to anon, rate limited),
--      payment requests by a company admin (bank transfer + receipt image), approved by the platform.
--
-- Run AFTER db/38 and db/39. Safe to run twice.

begin;

-- ---------------------------------------------------------------- 1. plans
alter table public.plans add column if not exists price_year numeric(12,2);
alter table public.plans add column if not exists price_from boolean not null default false;  -- "starts from"

insert into public.plans(code, name, name_ar, sort) values ('advanced', 'Advanced', 'متقدمة', 2)
  on conflict (code) do nothing;

-- companies on the old "basic" (25 users / 3 projects) keep those limits: they move to advanced
-- (only on the first run: while basic still has the old 25-user limit)
update public.subscriptions set plan = 'advanced'
 where plan = 'basic' and status <> 'trial' and (select max_users from public.plans where code = 'basic') = 25;
-- the old trial plan becomes Basic on trial
update public.subscriptions set plan = 'basic' where plan = 'trial';

update public.plans set name = 'Basic', name_ar = 'أساسية', price_month = 3500, price_year = 35000, price_from = false,
       max_users = 5, max_projects = 1, max_activities = 2000, sort = 1, active = true,
       features = '{"report":false,"p6":false,"qc":false,"assistant":false}' where code = 'basic';
update public.plans set name = 'Advanced', name_ar = 'متقدمة', price_month = 8500, price_year = 85000, price_from = false,
       max_users = 25, max_projects = 3, max_activities = 10000, sort = 2, active = true,
       features = '{"report":true,"p6":false,"qc":false,"assistant":false}' where code = 'advanced';
update public.plans set name = 'Pro', name_ar = 'احترافية', price_month = 18000, price_year = 180000, price_from = false,
       max_users = 100, max_projects = 15, max_activities = 50000, sort = 3, active = true,
       features = '{"report":true,"p6":true,"qc":true,"assistant":false}' where code = 'pro';
update public.plans set name = 'Enterprise', name_ar = 'مؤسسات', price_month = 35000, price_year = 350000, price_from = true,
       max_users = null, max_projects = null, max_activities = null, sort = 4, active = true,
       features = '{"report":true,"p6":true,"qc":true,"assistant":false}' where code = 'enterprise';
update public.plans set active = false, sort = 9 where code = 'trial';

-- anyone (also the public pricing page) may read the active plans
drop policy if exists plans_read on public.plans;
create policy plans_read on public.plans for select to anon, authenticated using (active or auth.uid() is not null);
grant select on public.plans to anon;

-- ---------------------------------------------------------------- 2. features
create or replace function public.company_feature(k text) returns boolean
  language sql stable security definer set search_path = public
as $$ select coalesce(((public.plan_of(public.app_company())).features ->> k)::boolean, false) $$;
revoke all on function public.company_feature(text) from public, anon;
grant execute on function public.company_feature(text) to authenticated;

drop policy if exists plan_feat_report on public.weekly_reports;
create policy plan_feat_report on public.weekly_reports as restrictive for insert to authenticated
  with check (public.company_feature('report') or public.is_platform_admin());
drop policy if exists plan_feat_qc on public.inspection_requests;
create policy plan_feat_qc on public.inspection_requests as restrictive for insert to authenticated
  with check (public.company_feature('qc') or public.is_platform_admin());

do $$ begin
  if to_regclass('private.assistant_log') is not null then
    create or replace function public.assistant_take(p_limit int default 60)
    returns int language plpgsql security definer set search_path = public, private as $f$
    declare n int; d date := (now() at time zone 'Africa/Cairo')::date;
    begin
      if auth.uid() is null or not app_has_access() or not public.company_feature('assistant') then return -2; end if;
      select count(*) into n from private.assistant_log
       where user_id = auth.uid() and kind = 'q' and (at at time zone 'Africa/Cairo')::date = d;
      if n >= greatest(1, least(p_limit, 500)) then return -1; end if;
      insert into private.assistant_log(user_id, kind) values (auth.uid(), 'q');
      return greatest(1, least(p_limit, 500)) - n - 1;
    end $f$;
    revoke all on function public.assistant_take(int) from public, anon;
    grant execute on function public.assistant_take(int) to authenticated;
  end if;
end $$;

-- new companies: 14-day trial on Basic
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
      values (v, 'basic', 'trial', current_date + 14, auth.uid());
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

-- a trial is Basic only: a company on trial cannot be put on a higher plan without paying
create or replace function public.platform_set_subscription(p_company uuid, p_plan text, p_status text, p_ends_at date,
                                                           p_note text default null, p_grace int default null)
 returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if p_status = 'trial' and p_plan <> 'basic' then raise exception 'The free trial is on the Basic plan only'; end if;
  insert into subscriptions(company_id, plan, status, ends_at, note, grace_days, updated_at, updated_by)
    values (p_company, p_plan, p_status, p_ends_at, p_note, coalesce(p_grace, 7), now(), auth.uid())
  on conflict (company_id) do update set plan = excluded.plan, status = excluded.status, ends_at = excluded.ends_at,
    note = coalesce(excluded.note, subscriptions.note), grace_days = coalesce(p_grace, subscriptions.grace_days),
    updated_at = now(), updated_by = auth.uid();
  insert into audit_log(table_name, row_id, action, actor, new_row, company_id)
    values ('subscriptions', p_company::text, 'UPDATE', auth.uid(),
            (select to_jsonb(s) from subscriptions s where s.company_id = p_company), p_company);
end $$;

-- ---------------------------------------------------------------- 3. trial requests (public pricing page)
create table if not exists public.trial_requests (
  id bigserial primary key,
  company_name text not null check (length(company_name) between 2 and 120),
  contact_name text not null check (length(contact_name) between 2 and 120),
  contact text not null check (length(contact) between 5 and 120),
  status text not null default 'new' check (status in ('new','done','rejected')),
  company_id uuid references public.companies(id) on delete set null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);
alter table public.trial_requests enable row level security;
revoke all on public.trial_requests from anon, authenticated;
revoke all on sequence public.trial_requests_id_seq from anon, authenticated;

create or replace function public.request_trial(p_company text, p_name text, p_contact text)
 returns boolean language plpgsql security definer set search_path = public
as $$
declare c text := lower(trim(coalesce(p_contact, '')));
begin
  if length(trim(coalesce(p_company, ''))) < 2 or length(trim(coalesce(p_name, ''))) < 2 or length(c) < 5 then
    raise exception 'TRIAL_FIELDS';
  end if;
  -- the same contact once a day; at most 30 new requests a day in total
  if exists (select 1 from trial_requests where lower(contact) = c and created_at > now() - interval '1 day') then return true; end if;
  if (select count(*) from trial_requests where created_at > now() - interval '1 day') >= 30 then raise exception 'TRIAL_BUSY'; end if;
  insert into trial_requests(company_name, contact_name, contact)
    values (left(trim(p_company), 120), left(trim(p_name), 120), left(trim(p_contact), 120));
  return true;
end $$;
revoke all on function public.request_trial(text, text, text) from public;
grant execute on function public.request_trial(text, text, text) to anon, authenticated;

create or replace function public.platform_trial_requests()
 returns setof public.trial_requests language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query select * from trial_requests
    where status = 'new' or created_at > now() - interval '30 days' order by (status = 'new') desc, created_at desc limit 200;
end $$;

create or replace function public.platform_trial_decide(p_id bigint, p_status text, p_company uuid default null)
 returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if p_status not in ('new','done','rejected') then raise exception 'Bad status'; end if;
  update trial_requests set status = p_status, company_id = coalesce(p_company, company_id),
         decided_at = now(), decided_by = auth.uid() where id = p_id;
end $$;

-- ---------------------------------------------------------------- 4. payment requests (bank transfer + receipt)
create table if not exists public.payment_requests (
  id bigserial primary key,
  company_id uuid not null references public.companies(id) on delete cascade,
  plan text not null references public.plans(code),
  period text not null check (period in ('month','year')),
  amount numeric(12,2) not null,
  reference text check (length(reference) <= 120),
  receipt_path text check (length(receipt_path) <= 300),
  note text check (length(note) <= 500),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  reply text check (length(reply) <= 500),
  payment_id bigint references public.subscription_payments(id) on delete set null,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);
alter table public.payment_requests enable row level security;
revoke all on public.payment_requests from anon, authenticated;
grant select on public.payment_requests to authenticated;
drop policy if exists payreq_read on public.payment_requests;
create policy payreq_read on public.payment_requests for select to authenticated
  using (company_id = public.app_company() and public.app_role() = 'admin');

-- the company admin asks to pay for a plan; the amount comes from the plan, never from the browser
create or replace function public.company_payment_request(p_plan text, p_period text, p_reference text default null,
                                                         p_receipt text default null, p_note text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare co uuid := public.app_company(); pl public.plans; v bigint;
begin
  if co is null or public.app_role() is distinct from 'admin' then raise exception 'Only the company administrator can do this'; end if;
  select * into pl from plans where code = p_plan and active;
  if pl.code is null or pl.code = 'trial' then raise exception 'Unknown plan'; end if;
  if p_period not in ('month','year') then raise exception 'Bad period'; end if;
  if p_receipt is not null and split_part(p_receipt, '/', 1) <> co::text then raise exception 'Bad receipt'; end if;
  if (select count(*) from payment_requests where company_id = co and status = 'pending') >= 3 then
    raise exception 'PAY_PENDING';
  end if;
  insert into payment_requests(company_id, plan, period, amount, reference, receipt_path, note)
    values (co, pl.code, p_period, case when p_period = 'year' then coalesce(pl.price_year, pl.price_month * 10) else pl.price_month end,
            nullif(left(trim(coalesce(p_reference, '')), 120), ''), p_receipt, nullif(left(trim(coalesce(p_note, '')), 500), ''))
    returning id into v;
  return v;
end $$;

create or replace function public.platform_payment_requests()
 returns table(id bigint, company_id uuid, company_code text, company_name text, plan text, period text, amount numeric,
               reference text, receipt_path text, note text, status text, reply text, created_at timestamptz, decided_at timestamptz)
 language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query select r.id, r.company_id, c.code, c.name, r.plan, r.period, r.amount, r.reference, r.receipt_path, r.note,
                      r.status, r.reply, r.created_at, r.decided_at
    from payment_requests r join companies c on c.id = r.company_id
    where r.status = 'pending' or r.created_at > now() - interval '60 days'
    order by (r.status = 'pending') desc, r.created_at desc limit 200;
end $$;

-- approve = record the payment, move the company to that plan, active, and extend the end date
create or replace function public.platform_payment_decide(p_id bigint, p_ok boolean, p_reply text default null)
 returns void language plpgsql security definer set search_path = public
as $$
declare r public.payment_requests; s public.subscriptions; base date; till date; pay bigint;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  select * into r from payment_requests where id = p_id for update;
  if r.id is null then raise exception 'Not found'; end if;
  if r.status <> 'pending' then raise exception 'Already decided'; end if;
  if not p_ok then
    update payment_requests set status = 'rejected', reply = nullif(left(trim(coalesce(p_reply, '')), 500), ''),
           decided_at = now(), decided_by = auth.uid() where id = p_id;
    return;
  end if;
  select * into s from subscriptions where company_id = r.company_id;
  -- a paid period continues from the current end date if it is still running (not from a trial's end)
  base := case when s.status = 'active' and s.plan = r.plan and s.ends_at >= current_date then s.ends_at else current_date end;
  till := base + case when r.period = 'year' then interval '1 year' else interval '1 month' end;
  insert into subscription_payments(company_id, amount, paid_at, period_to, method, reference, note, created_by)
    values (r.company_id, r.amount, current_date, till, 'bank', r.reference,
            r.plan || ' / ' || r.period || ' · request #' || r.id, auth.uid())
    returning id into pay;
  insert into subscriptions(company_id, plan, status, ends_at, updated_at, updated_by)
    values (r.company_id, r.plan, 'active', till, now(), auth.uid())
  on conflict (company_id) do update set plan = excluded.plan, status = 'active', ends_at = excluded.ends_at,
    updated_at = now(), updated_by = auth.uid();
  update payment_requests set status = 'approved', reply = nullif(left(trim(coalesce(p_reply, '')), 500), ''),
         payment_id = pay, decided_at = now(), decided_by = auth.uid() where id = p_id;
  insert into audit_log(table_name, row_id, action, actor, new_row, company_id)
    values ('subscriptions', r.company_id::text, 'PAYMENT', auth.uid(),
            (select to_jsonb(x) from subscriptions x where x.company_id = r.company_id), r.company_id);
end $$;

-- ---------------------------------------------------------------- 5. receipts bucket (private, images / PDF, 5 MB)
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
  values ('receipts', 'receipts', false, 5242880, array['image/jpeg','image/png','image/webp','application/pdf'])
  on conflict (id) do update set public = false, file_size_limit = 5242880,
    allowed_mime_types = array['image/jpeg','image/png','image/webp','application/pdf'];

drop policy if exists receipts_insert on storage.objects;
create policy receipts_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'receipts' and public.app_role() = 'admin'
              and split_part(name, '/', 1) = public.app_company()::text);
drop policy if exists receipts_read on storage.objects;
create policy receipts_read on storage.objects for select to authenticated
  using (bucket_id = 'receipts' and ((public.app_role() = 'admin' and split_part(name, '/', 1) = public.app_company()::text)
                                     or public.is_platform_admin()));

-- ---------------------------------------------------------------- 6. my_company: prices + pending payment
create or replace function public.my_company() returns jsonb
 language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'id', c.id, 'code', c.code, 'name', c.name, 'name_ar', c.name_ar, 'status', c.status,
    'is_owner', c.owner_id = auth.uid(),
    'platform_admin', public.is_platform_admin(),
    'platform_member', public.is_platform_member(),
    'plan', p.code, 'plan_name', p.name, 'plan_name_ar', p.name_ar, 'features', p.features,
    'price_month', p.price_month, 'price_year', p.price_year,
    'max_users', p.max_users, 'max_projects', p.max_projects, 'max_activities', p.max_activities,
    'sub_status', s.status, 'ends_at', s.ends_at, 'grace_days', s.grace_days,
    'writable', public.company_writable(c.id),
    'users', (select count(*) from profiles x where x.company_id = c.id and x.active and (x.role <> 'site' or x.discipline is not null)),
    'projects', (select count(*) from projects x where x.company_id = c.id),
    'activities', (select count(*) from activities x where x.company_id = c.id))
  from companies c left join subscriptions s on s.company_id = c.id left join plans p on p.code = s.plan
  where c.id = public.app_company()
$$;

do $$
declare f text;
begin
  foreach f in array array['public.platform_trial_requests()','public.platform_trial_decide(bigint,text,uuid)',
                           'public.company_payment_request(text,text,text,text,text)',
                           'public.platform_payment_requests()','public.platform_payment_decide(bigint,boolean,text)',
                           'public.platform_save_company(uuid,text,text,text,text)',
                           'public.platform_set_subscription(uuid,text,text,date,text,integer)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

commit;
