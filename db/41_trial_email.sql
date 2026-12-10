-- 41_trial_email.sql — trial requests carry an e-mail (required) + phone (optional) (Ahmed 2026-12-09)
-- The welcome e-mail with the sign-in name and a temporary password is sent by the Edge Function `mailer`
-- (SMTP secrets set by Ahmed in Supabase). The user must change the temporary password at first sign-in (app).
-- Also (Ahmed 2026-12-09 "do all 7"):
--   companies.contact_email = where customer e-mails go (set when the platform creates the company admin)
--   e-mails sent by the database through the `mailer` Edge Function (pg_net), checked with a secret that never
--   leaves the database (private.mail_config; the function asks mail_hook_ok() with its service key):
--     · new trial request  → the platform owner (secret ADMIN_EMAIL in the function)
--     · trial ends in 4 days and in 1 day (day 10 and 13) → the company, daily cron 07:00 UTC
--     · payment approved / rejected → the company
--   platform_trial_requests() adds duplicate warnings (same e-mail already a user / another request / company name).
-- Run AFTER db/40. Safe to run twice.

begin;

alter table public.trial_requests add column if not exists email text check (email is null or length(email) between 5 and 160);
alter table public.trial_requests alter column contact drop not null;
alter table public.trial_requests drop constraint if exists trial_requests_contact_check;
alter table public.trial_requests add constraint trial_requests_contact_check check (contact is null or length(contact) between 5 and 120);

drop function if exists public.request_trial(text, text, text);
drop function if exists public.request_trial(text, text, text, text);
create function public.request_trial(p_company text, p_name text, p_email text, p_phone text default null)
 returns boolean language plpgsql security definer set search_path = public
as $$
declare e text := lower(trim(coalesce(p_email, ''))); ph text := nullif(trim(coalesce(p_phone, '')), '');
begin
  -- no line breaks / control characters in names (they go into e-mail subjects)
  p_company := regexp_replace(coalesce(p_company, ''), '[[:cntrl:]]+', ' ', 'g');
  p_name := regexp_replace(coalesce(p_name, ''), '[[:cntrl:]]+', ' ', 'g');
  if length(trim(coalesce(p_company, ''))) < 2 or length(trim(coalesce(p_name, ''))) < 2
     or e !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' or length(e) > 160 then
    raise exception 'TRIAL_FIELDS';
  end if;
  if ph is not null and (length(ph) > 40 or length(regexp_replace(ph, '[^0-9]', '', 'g')) < 8) then raise exception 'TRIAL_FIELDS'; end if;
  -- the same e-mail once a day; at most 30 new requests a day in total
  if exists (select 1 from trial_requests where lower(email) = e and created_at > now() - interval '1 day') then return true; end if;
  if (select count(*) from trial_requests where created_at > now() - interval '1 day') >= 30 then raise exception 'TRIAL_BUSY'; end if;
  insert into trial_requests(company_name, contact_name, email, contact)
    values (left(trim(p_company), 120), left(trim(p_name), 120), e, ph);
  return true;
end $$;
revoke all on function public.request_trial(text, text, text, text) from public;
grant execute on function public.request_trial(text, text, text, text) to anon, authenticated;

-- ---------------------------------------------------------------- company contact e-mail
alter table public.companies add column if not exists contact_email text check (contact_email is null or length(contact_email) between 5 and 160);

create or replace function public.platform_set_contact(p_company uuid, p_email text)
 returns void language plpgsql security definer set search_path = public
as $$
declare e text := nullif(lower(trim(coalesce(p_email, ''))), '');
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if e is not null and (e !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' or length(e) > 160) then raise exception 'BAD_EMAIL'; end if;
  update companies set contact_email = e where id = p_company;
end $$;
revoke all on function public.platform_set_contact(uuid, text) from public, anon;
grant execute on function public.platform_set_contact(uuid, text) to authenticated;

-- ---------------------------------------------------------------- mail hook (database → mailer function)
create table if not exists private.mail_config(
  id int primary key default 1 check (id = 1),
  fn_url text not null,
  secret text not null default encode(extensions.gen_random_bytes(24), 'hex'));
revoke all on private.mail_config from public, anon, authenticated;
-- the v2 test project; on live change the URL to the live project's function
insert into private.mail_config(id, fn_url) values (1, 'https://kgqashsqpmacwxyolfjs.supabase.co/functions/v1/mailer')
  on conflict (id) do nothing;

-- the mailer function (service key) checks a hook call's secret here
create or replace function public.mail_hook_ok(p_secret text) returns boolean
  language sql stable security definer set search_path = private
as $$ select exists (select 1 from private.mail_config where secret = p_secret and length(p_secret) >= 32) $$;
revoke all on function public.mail_hook_ok(text) from public, anon, authenticated;
grant execute on function public.mail_hook_ok(text) to service_role;

create or replace function public.mail_send(p jsonb) returns void
  language plpgsql security definer set search_path = public, private
as $$
declare c private.mail_config;
begin
  select * into c from private.mail_config where id = 1;
  if c.fn_url is null then return; end if;
  perform net.http_post(url := c.fn_url, body := p,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-mail-secret', c.secret),
    timeout_milliseconds := 15000);
exception when others then return;
end $$;
revoke all on function public.mail_send(jsonb) from public, anon, authenticated;

-- new trial request → e-mail to the platform owner
create or replace function public.trial_request_mail() returns trigger
  language plpgsql security definer set search_path = public
as $$
begin
  perform public.mail_send(jsonb_build_object('kind', 'new_trial', 'company', new.company_name, 'name', new.contact_name,
                                              'email', new.email, 'phone', new.contact));
  return new;
end $$;
revoke all on function public.trial_request_mail() from public, anon, authenticated;
drop trigger if exists z_trial_mail on public.trial_requests;
create trigger z_trial_mail after insert on public.trial_requests for each row execute function public.trial_request_mail();

-- trial ending reminders (4 days left = day 10, 1 day left = day 13)
create or replace function public.send_trial_reminders() returns int
  language plpgsql security definer set search_path = public
as $$
declare r record; n int := 0;
begin
  for r in select c.name, c.contact_email, s.ends_at - current_date as left_days, s.ends_at
             from companies c join subscriptions s on s.company_id = c.id
            where s.status = 'trial' and c.status = 'active' and c.contact_email is not null
              and s.ends_at - current_date in (4, 1) loop
    perform public.mail_send(jsonb_build_object('kind', 'trial_end', 'to', r.contact_email, 'company', r.name,
                                                'days', r.left_days, 'ends', r.ends_at));
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.send_trial_reminders() from public, anon, authenticated;
do $$ begin
  perform cron.unschedule('injaz-trial-reminders');
exception when others then null; end $$;
select cron.schedule('injaz-trial-reminders', '0 7 * * *', 'select public.send_trial_reminders()');

-- payment approved / rejected → e-mail to the company (same body as db/40 + the mail at the end)
create or replace function public.platform_payment_decide(p_id bigint, p_ok boolean, p_reply text default null)
 returns void language plpgsql security definer set search_path = public
as $$
declare r public.payment_requests; s public.subscriptions; base date; till date; pay bigint; co public.companies; pl public.plans;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  select * into r from payment_requests where id = p_id for update;
  if r.id is null then raise exception 'Not found'; end if;
  if r.status <> 'pending' then raise exception 'Already decided'; end if;
  select * into co from companies where id = r.company_id;
  select * into pl from plans where code = r.plan;
  if not p_ok then
    update payment_requests set status = 'rejected', reply = nullif(left(trim(coalesce(p_reply, '')), 500), ''),
           decided_at = now(), decided_by = auth.uid() where id = p_id;
    if co.contact_email is not null then
      perform public.mail_send(jsonb_build_object('kind', 'pay_rejected', 'to', co.contact_email, 'company', co.name,
        'plan', pl.name, 'plan_ar', pl.name_ar, 'amount', r.amount, 'reply', nullif(trim(coalesce(p_reply, '')), '')));
    end if;
    return;
  end if;
  select * into s from subscriptions where company_id = r.company_id;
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
  if co.contact_email is not null then
    perform public.mail_send(jsonb_build_object('kind', 'pay_ok', 'to', co.contact_email, 'company', co.name,
      'plan', pl.name, 'plan_ar', pl.name_ar, 'amount', r.amount, 'period', r.period, 'ends', till,
      'reply', nullif(trim(coalesce(p_reply, '')), '')));
  end if;
end $$;

-- trial requests with duplicate warnings
drop function if exists public.platform_trial_requests();
create function public.platform_trial_requests()
 returns table(id bigint, company_name text, contact_name text, email text, contact text, status text, company_id uuid,
               created_at timestamptz, dup_user boolean, dup_req int, dup_company boolean)
 language plpgsql stable security definer set search_path = public, auth
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query select t.id, t.company_name, t.contact_name, t.email, t.contact, t.status, t.company_id, t.created_at,
      exists (select 1 from auth.users u where lower(u.email) = lower(t.email)
              union all select 1 from companies c where lower(c.contact_email) = lower(t.email)),
      (select count(*)::int from trial_requests o where o.id <> t.id and lower(o.email) = lower(t.email)),
      exists (select 1 from companies c where lower(c.name) = lower(t.company_name) or lower(coalesce(c.name_ar, '')) = lower(t.company_name))
    from trial_requests t
    where t.status = 'new' or t.created_at > now() - interval '30 days'
    order by (t.status = 'new') desc, t.created_at desc limit 200;
end $$;
revoke all on function public.platform_trial_requests() from public, anon;
grant execute on function public.platform_trial_requests() to authenticated;


-- ---------------------------------------------------------------- input checks found in testing (2026-12-09)
-- a company cannot ask to pay for a plan smaller than what it already uses, nor self-pay a "from" (negotiated) plan
create or replace function public.company_payment_request(p_plan text, p_period text, p_reference text default null,
                                                         p_receipt text default null, p_note text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare co uuid := public.app_company(); pl public.plans; v bigint; nu int; np int; na int;
begin
  if co is null or public.app_role() is distinct from 'admin' then raise exception 'Only the company administrator can do this'; end if;
  select * into pl from plans where code = p_plan and active;
  if pl.code is null or pl.code = 'trial' then raise exception 'Unknown plan'; end if;
  if coalesce(pl.price_from, false) then raise exception 'PLAN_CONTACT'; end if;
  if p_period not in ('month','year') then raise exception 'Bad period'; end if;
  select count(*) into nu from profiles x where x.company_id = co and x.active and (x.role <> 'site' or x.discipline is not null);
  select count(*) into np from projects where company_id = co;
  select count(*) into na from activities where company_id = co;
  if pl.max_users is not null and nu > pl.max_users then raise exception 'PLAN_SMALL:users:%:%', nu, pl.max_users; end if;
  if pl.max_projects is not null and np > pl.max_projects then raise exception 'PLAN_SMALL:projects:%:%', np, pl.max_projects; end if;
  if pl.max_activities is not null and na > pl.max_activities then raise exception 'PLAN_SMALL:activities:%:%', na, pl.max_activities; end if;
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

-- company name required; a taken code gives a clear message
create or replace function public.platform_save_company(p_id uuid, p_code text, p_name text, p_name_ar text default null,
                                                       p_status text default 'active')
 returns uuid language plpgsql security definer set search_path = public
as $$
declare v uuid; cd text := lower(trim(coalesce(p_code, '')));
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'CO_NAME'; end if;
  if p_id is null then
    if cd !~ '^[a-z0-9][a-z0-9-]{1,29}$' then raise exception 'CO_CODE'; end if;
    if exists (select 1 from companies where code = cd) then raise exception 'CODE_TAKEN'; end if;
    insert into companies(code, name, name_ar, status)
      values (cd, left(trim(p_name), 120), nullif(left(trim(coalesce(p_name_ar, '')), 120), ''), coalesce(p_status, 'active'))
      returning id into v;
    insert into subscriptions(company_id, plan, status, ends_at, updated_by)
      values (v, 'basic', 'trial', current_date + 14, auth.uid());
    insert into app_settings(company_id, key, value) values
      (v, 'cutoff_dow', '4'::jsonb), (v, 'require_cm', 'true'::jsonb),
      (v, 'stale_days', '7'::jsonb), (v, 'delay_threshold', '10'::jsonb);
  else
    update companies set name = left(trim(p_name), 120), name_ar = nullif(left(trim(coalesce(p_name_ar, '')), 120), ''), status = coalesce(p_status, status)
      where id = p_id returning id into v;
    if v is null then raise exception 'Company not found'; end if;
  end if;
  insert into audit_log(table_name, row_id, action, actor, new_row, company_id)
    values ('companies', v::text, case when p_id is null then 'INSERT' else 'UPDATE' end, auth.uid(),
            (select to_jsonb(c) from companies c where c.id = v), v);
  return v;
end $$;

commit;
