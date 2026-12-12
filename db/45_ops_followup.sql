-- 45: easier follow-up for the platform owner + smoother support for customers (2026-12-12, Ahmed: "اعملهم كلهم").
-- Run after db/44. Adds:
--   1. private.todo_items() + platform_todo()      "what needs you today" list (also used by the morning e-mail)
--   2. company health (green / yellow / red) in platform_dashboard().usage
--   3. reply_templates + platform_templates / _template_save / _template_delete   (saved ticket replies)
--   4. ticket attachments: ticket_messages.att + private bucket ticket-files, company_ticket_open/reply take p_att
--   5. auto acknowledgement e-mail (kind ticket_ack) when a company opens a ticket
--   6. announcements + platform_announcements / platform_announce_save / active_announcements
--   7. send_daily_ops(): morning digest to ADMIN_EMAIL (kind daily_digest) + day-3 nudge to trial companies
--      that have no schedule yet (kind trial_nudge, once per company) — pg_cron 06:00 UTC = 08:00 Cairo

-- ───────── 2. health of a company ─────────
-- green = used this week; yellow = nobody signed in for 7 days, or a trial with no schedule after 3 days;
-- red = no sign-in for 14 days, or no progress update for 14 days while it has a schedule (only after 14 days of age)
create or replace function private.co_health(p_company uuid) returns jsonb
  language sql stable security definer set search_path = public
as $$
  with c as (select * from companies where id = p_company),
  x as (select
    (select max(l.at) from login_log l join profiles p on p.id = l.user_id where p.company_id = p_company) as last_login,
    (select max(u.created_at) from progress_updates u where u.company_id = p_company and coalesce(u.source,'user') not in ('demo','opening')) as last_upd,
    (select count(*) from activities a where a.company_id = p_company and not coalesce(a.is_demo,false)) as acts,
    (select created_at from c) as born)
  select jsonb_build_object('last_login', last_login, 'last_upd', last_upd, 'acts', acts,
    'h', case
      when born > now() - interval '3 days' then 'green'
      when coalesce(last_login, born) < now() - interval '14 days' then 'red'
      when acts > 0 and born < now() - interval '14 days' and coalesce(last_upd, born) < now() - interval '14 days' then 'red'
      when coalesce(last_login, born) < now() - interval '7 days' then 'yellow'
      when acts = 0 then 'yellow'
      else 'green' end,
    'why', case
      when born > now() - interval '3 days' then 'new'
      when coalesce(last_login, born) < now() - interval '14 days' then 'no_login14'
      when acts > 0 and born < now() - interval '14 days' and coalesce(last_upd, born) < now() - interval '14 days' then 'no_upd14'
      when coalesce(last_login, born) < now() - interval '7 days' then 'no_login7'
      when acts = 0 then 'no_schedule'
      else 'ok' end)
  from x
$$;
revoke all on function private.co_health(uuid) from public, anon, authenticated;

-- ───────── 1. what needs the owner today ─────────
-- urgency: 1 = today, 2 = soon, 3 = when you can
create or replace function private.todo_items() returns jsonb
  language sql stable security definer set search_path = public
as $$
  with inj as (select id from companies where code = 'injaz'),
  items as (
    select 1 as u, 'trial' as k, r.id::text as id, r.company_name as t, coalesce(r.contact_name,'') || ' · ' || coalesce(r.email, r.contact, '') as s, r.created_at as at
      from trial_requests r where r.status = 'new'
    union all
    select 1, 'pay', p.id::text, c.name, p.plan || ' · ' || p.amount::text || ' EGP', p.created_at
      from payment_requests p join companies c on c.id = p.company_id where p.status = 'pending'
    union all
    select case when t.priority = 'urgent' or t.updated_at < now() - interval '24 hours' then 1 else 2 end, 'ticket', t.id::text,
           c.name, 'T-' || t.id || ' · ' || t.subject, t.updated_at
      from support_tickets t join companies c on c.id = t.company_id where t.status = 'new' and t.last_from = 'customer'
    union all
    select 2, 'change', r.id::text, c.name, r.kind || coalesce(' → ' || r.new_val, ''), r.created_at
      from change_requests r join companies c on c.id = r.company_id where r.status = 'new'
    union all
    select case when s.ends_at - current_date <= 1 then 1 else 2 end, 'trial_end', c.id::text, c.name,
           (s.ends_at - current_date)::text, s.ends_at::timestamptz
      from subscriptions s join companies c on c.id = s.company_id
     where s.status = 'trial' and c.status = 'active' and s.ends_at - current_date between 0 and 3 and c.id not in (select id from inj)
    union all
    select 2, 'health', c.id::text, c.name, h->>'why', coalesce((h->>'last_login')::timestamptz, c.created_at)
      from companies c cross join lateral (select private.co_health(c.id) as h) z
     where c.id not in (select id from inj) and c.status = 'active' and h->>'h' = 'red'
    union all
    select 3, 'never', p.company_id::text, c.name, count(*)::text, min(u.created_at)
      from profiles p join auth.users u on u.id = p.id join companies c on c.id = p.company_id
     where p.active and c.id not in (select id from inj) and u.last_sign_in_at is null
       and u.created_at < now() - interval '2 days'
       and not exists (select 1 from login_log l where l.user_id = p.id)
     group by p.company_id, c.name)
  select coalesce(jsonb_agg(jsonb_build_object('u', u, 'k', k, 'id', id, 't', t, 's', s, 'at', at) order by u, at), '[]') from items
$$;
revoke all on function private.todo_items() from public, anon, authenticated;

create or replace function public.platform_todo() returns jsonb
  language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return private.todo_items();
end $$;
revoke all on function public.platform_todo() from public, anon;
grant execute on function public.platform_todo() to authenticated;

-- platform_dashboard: same as db/43 + health per company in usage
create or replace function public.platform_dashboard()
 returns jsonb language plpgsql stable security definer set search_path = public
as $$
declare inj uuid := (select id from companies where code = 'injaz'); res jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  with usr as (
    select p.id, p.full_name, p.role::text as role, p.discipline::text as disc, p.company_id, u.email::text as email, u.created_at,
           u.last_sign_in_at, (u.raw_user_meta_data->>'temp_pw') = 'true' as temp_pw,
           (select max(l.at) from login_log l where l.user_id = p.id) as last_login
      from profiles p join auth.users u on u.id = p.id
     where p.active and p.company_id is distinct from inj and (p.role <> 'site' or p.discipline is not null)),
  act as (select distinct l.user_id, l.at > now() - interval '7 days' as w7 from login_log l where l.at > now() - interval '30 days'),
  phones as (select distinct on (company_id) company_id, contact as phone from trial_requests
              where company_id is not null and contact is not null order by company_id, created_at desc)
  select jsonb_build_object(
    'kpi', jsonb_build_object(
      'companies', (select count(*) from companies where id is distinct from inj),
      'trials_new', (select count(*) from trial_requests where status = 'new'),
      'trials_today', (select count(*) from trial_requests where status = 'new' and created_at > now() - interval '24 hours'),
      'pays_pending', (select count(*) from payment_requests where status = 'pending'),
      'pays_sum', (select coalesce(sum(amount), 0) from payment_requests where status = 'pending'),
      'quotes_open', (select count(*) from quotations where status in ('draft','sent')),
      'quotes_sum', (select coalesce(sum(amount), 0) from quotations where status in ('draft','sent')),
      'tickets_open', (select count(*) from support_tickets where status <> 'closed'),
      'tickets_urgent', (select count(*) from support_tickets where status <> 'closed' and priority = 'urgent'),
      'tickets_me', (select count(*) from support_tickets where status = 'new'),
      'changes_open', (select count(*) from change_requests where status in ('new','review','wait_pay')),
      'users', (select count(*) from usr),
      'active7', (select count(distinct a.user_id) from act a join usr on usr.id = a.user_id where a.w7),
      'active30', (select count(distinct a.user_id) from act a join usr on usr.id = a.user_id),
      'never', (select count(*) from usr where usr.last_sign_in_at is null and usr.last_login is null),
      'never_cos', (select count(distinct company_id) from usr where usr.last_sign_in_at is null and usr.last_login is null)),
    'never', (select coalesce(jsonb_agg(jsonb_build_object('id', usr.id, 'name', usr.full_name, 'email', usr.email, 'role', usr.role,
                'disc', usr.disc, 'company', c.name, 'code', c.code, 'created_at', usr.created_at, 'phone', ph.phone,
                'owner', c.owner_id = usr.id, 'contact', c.contact_email) order by usr.created_at), '[]')
              from usr join companies c on c.id = usr.company_id left join phones ph on ph.company_id = usr.company_id
             where usr.last_sign_in_at is null and usr.last_login is null),
    'usage', (select coalesce(jsonb_agg(x order by x->>'last' desc nulls last), '[]') from (
              select jsonb_build_object('id', c.id, 'name', c.name, 'code', c.code, 'plan', s.plan, 'sub', s.status, 'ends', s.ends_at,
                'max', pl.max_users, 'users', (select count(*) from usr where usr.company_id = c.id),
                'active7', (select count(distinct a.user_id) from act a join usr on usr.id = a.user_id where a.w7 and usr.company_id = c.id),
                'never', (select count(*) from usr where usr.company_id = c.id and usr.last_sign_in_at is null and usr.last_login is null),
                'last', (select max(usr.last_login) from usr where usr.company_id = c.id),
                'phone', (select ph.phone from phones ph where ph.company_id = c.id), 'contact', c.contact_email,
                'health', private.co_health(c.id)) as x
                from companies c left join subscriptions s on s.company_id = c.id left join plans pl on pl.code = s.plan
               where c.id is distinct from inj) q),
    'heat', (select coalesce(jsonb_agg(jsonb_build_array(d, h, n)), '[]') from (
              select extract(dow from l.at at time zone 'Africa/Cairo')::int as d, extract(hour from l.at at time zone 'Africa/Cairo')::int as h,
                     count(*)::int as n
                from login_log l join usr on usr.id = l.user_id
               where l.at > now() - interval '30 days' group by 1, 2) z),
    'todo', private.todo_items(),
    'at', now()) into res;
  return res;
end $$;

-- ───────── 3. saved replies for tickets ─────────
create table if not exists public.reply_templates (
  id bigserial primary key,
  title text not null check (length(title) between 2 and 60),
  body text not null check (length(body) between 2 and 3000),
  uses int not null default 0,
  created_at timestamptz not null default now()
);
alter table public.reply_templates enable row level security;
revoke all on public.reply_templates from public, anon, authenticated;
revoke all on sequence public.reply_templates_id_seq from public, anon, authenticated;
insert into public.reply_templates(title, body)
select * from (values
  ('استلمنا طلبك', 'أهلاً بحضرتك، استلمنا طلبك وبنشتغل عليه دلوقتي، وهنرد عليك في أقرب وقت. شكراً لصبرك.'),
  ('رفع الجدول الزمني', 'عشان ترفع الجدول الزمني: افتح تبويب «استيراد»، واختار ملف Primavera P6 بصيغة XER أو ملف Excel، وبعدين اضغط «تحويل وفحص» ثم «استيراد». لو ظهرت أخطاء ابعتلنا صورة منها.'),
  ('إضافة مهندس على مشروع', 'من تبويب «المستخدمين» اختار «حسب المشروع»، وبعدين اضغط على اسم المهندس جنب التخصص بتاعه في المشروع. هيظهرله المشروع أول ما يعمل تحديث للصفحة.'),
  ('نسيان كلمة السر', 'تقدر تعمل كلمة سر جديدة لأي حد في فريقك من تبويب «المستخدمين»، زرار «كلمة سر جديدة». ولو إنت الأدمن ونسيتها، قولنا ونبعتلك كلمة سر مؤقتة على إيميلك.'),
  ('تم الحل', 'تم حل المشكلة. لو لسه فيه أي حاجة رد على التذكرة دي وهنكمل معاك.')) v(title, body)
where not exists (select 1 from public.reply_templates);

create or replace function public.platform_templates() returns jsonb
  language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'title', title, 'body', body, 'uses', uses) order by uses desc, id), '[]')
            from reply_templates);
end $$;

create or replace function public.platform_template_save(p_id bigint, p_title text, p_body text) returns bigint
  language plpgsql security definer set search_path = public
as $$
declare t text := private.clean_text(regexp_replace(p_title, '\s+', ' ', 'g'), 60); b text := private.clean_text(p_body, 3000); v bigint;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if t is null or length(t) < 2 or b is null or length(b) < 2 then raise exception 'TPL_FIELDS'; end if;
  if p_id is null then
    if (select count(*) from reply_templates) >= 60 then raise exception 'TPL_MANY'; end if;
    insert into reply_templates(title, body) values (t, b) returning id into v;
  else
    update reply_templates set title = t, body = b where id = p_id returning id into v;
    if v is null then raise exception 'Not found'; end if;
  end if;
  return v;
end $$;

create or replace function public.platform_template_delete(p_id bigint) returns void
  language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  delete from reply_templates where id = p_id;
end $$;

create or replace function public.platform_template_used(p_id bigint) returns void
  language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  update reply_templates set uses = uses + 1 where id = p_id;
end $$;

revoke all on function public.platform_templates(), public.platform_template_save(bigint,text,text),
  public.platform_template_delete(bigint), public.platform_template_used(bigint) from public, anon;
grant execute on function public.platform_templates(), public.platform_template_save(bigint,text,text),
  public.platform_template_delete(bigint), public.platform_template_used(bigint) to authenticated;

-- ───────── 4. screenshots on tickets ─────────
alter table public.ticket_messages add column if not exists att text check (att is null or length(att) <= 200);

insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
  values ('ticket-files', 'ticket-files', false, 5242880, array['image/jpeg','image/png','image/webp'])
  on conflict (id) do update set public = false, file_size_limit = 5242880, allowed_mime_types = array['image/jpeg','image/png','image/webp'];
drop policy if exists ticket_files_insert on storage.objects;
create policy ticket_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'ticket-files' and public.app_role() = 'admin'
              and split_part(name, '/', 1) = public.app_company()::text);
drop policy if exists ticket_files_read on storage.objects;
create policy ticket_files_read on storage.objects for select to authenticated
  using (bucket_id = 'ticket-files' and ((public.app_role() = 'admin' and split_part(name, '/', 1) = public.app_company()::text)
                                         or public.is_platform_admin()));

-- an attachment path must sit in the company's own folder: <company id>/<name>.<jpg|jpeg|png|webp>
create or replace function private.att_ok(p_att text, p_co uuid) returns text
  language plpgsql immutable as $$
begin
  if p_att is null or p_att = '' then return null; end if;
  if p_att !~ ('^' || p_co::text || '/[A-Za-z0-9_-]{6,80}\.(jpg|jpeg|png|webp)$') then raise exception 'TICKET_FILE'; end if;
  return p_att;
end $$;

drop function if exists public.company_ticket_open(text, text, text);
create or replace function public.company_ticket_open(p_subject text, p_body text, p_priority text default 'normal', p_att text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare co uuid := private.co_admin_check(); s text := private.clean_text(regexp_replace(p_subject, '\s+', ' ', 'g'), 150);
        b text := private.clean_text(p_body, 3000); v bigint; a text := private.att_ok(p_att, co); to_ text;
begin
  if s is null or length(s) < 3 or b is null then raise exception 'TICKET_FIELDS'; end if;
  if (select count(*) from support_tickets where company_id = co and status <> 'closed') >= 10 then raise exception 'TICKET_BUSY'; end if;
  if (select count(*) from support_tickets where company_id = co and created_at > now() - interval '1 hour') >= 5 then raise exception 'TICKET_BUSY'; end if;
  insert into support_tickets(company_id, subject, priority) values (co, s, case when p_priority = 'urgent' then 'urgent' else 'normal' end)
    returning id into v;
  insert into ticket_messages(ticket_id, body, att) values (v, b, a);
  perform public.mail_send(jsonb_build_object('kind', 'new_ticket', 'no', 'T-' || v, 'subject', s, 'body', left(b, 800),
    'urgent', p_priority = 'urgent', 'company', (select name from companies where id = co), 'att', a is not null));
  -- 5. automatic acknowledgement to the customer
  to_ := private.co_mail_to(co);
  if to_ is not null then
    perform public.mail_send(jsonb_build_object('kind', 'ticket_ack', 'to', to_, 'no', 'T-' || v, 'subject', s,
      'urgent', p_priority = 'urgent', 'company', (select name from companies where id = co)));
  end if;
  return v;
end $$;

drop function if exists public.company_ticket_reply(bigint, text);
create or replace function public.company_ticket_reply(p_id bigint, p_body text, p_att text default null)
 returns void language plpgsql security definer set search_path = public
as $$
declare co uuid := private.co_admin_check(); b text := private.clean_text(p_body, 3000); t support_tickets; a text := private.att_ok(p_att, co);
begin
  select * into t from support_tickets where id = p_id and company_id = co;
  if t.id is null then raise exception 'Not found'; end if;
  if b is null and a is null then raise exception 'TICKET_FIELDS'; end if;
  if (select count(*) from ticket_messages m join support_tickets x on x.id = m.ticket_id
       where x.company_id = co and not m.from_platform and m.created_at > now() - interval '1 hour') >= 30 then raise exception 'TICKET_BUSY'; end if;
  insert into ticket_messages(ticket_id, body, att) values (p_id, coalesce(b, '📎'), a);
  update support_tickets set status = 'new', last_from = 'customer', updated_at = now() where id = p_id;
end $$;
revoke all on function public.company_ticket_open(text,text,text,text), public.company_ticket_reply(bigint,text,text) from public, anon;
grant execute on function public.company_ticket_open(text,text,text,text), public.company_ticket_reply(bigint,text,text) to authenticated;

create or replace function public.company_tickets()
 returns jsonb language sql stable security definer set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'subject', t.subject, 'priority', t.priority, 'status', t.status,
           'created_at', t.created_at, 'updated_at', t.updated_at,
           'msgs', (select coalesce(jsonb_agg(jsonb_build_object('p', m.from_platform, 'body', m.body, 'at', m.created_at, 'att', m.att) order by m.id), '[]')
                      from ticket_messages m where m.ticket_id = t.id)) order by t.updated_at desc), '[]')
    from support_tickets t where t.company_id = private.co_admin_check()
$$;

create or replace function public.platform_tickets()
 returns jsonb language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'company', c.name, 'code', c.code, 'subject', t.subject,
           'priority', t.priority, 'status', t.status, 'last_from', t.last_from, 'created_at', t.created_at, 'updated_at', t.updated_at,
           'msgs', (select coalesce(jsonb_agg(jsonb_build_object('p', m.from_platform, 'body', m.body, 'at', m.created_at, 'att', m.att) order by m.id), '[]')
                      from ticket_messages m where m.ticket_id = t.id))
           order by (t.status = 'closed'), (t.priority = 'urgent') desc, t.updated_at desc), '[]')
    from (select * from support_tickets where status <> 'closed' or updated_at > now() - interval '45 days' order by updated_at desc limit 300) t
    join companies c on c.id = t.company_id);
end $$;

-- ───────── 6. announcements ─────────
create table if not exists public.announcements (
  id bigserial primary key,
  title text not null check (length(title) between 2 and 80),
  body text check (length(body) <= 600),
  kind text not null default 'new' check (kind in ('new','info','warn')),
  audience text not null default 'all' check (audience in ('all','admins')),
  active boolean not null default true,
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.announcements enable row level security;
revoke all on public.announcements from public, anon, authenticated;
revoke all on sequence public.announcements_id_seq from public, anon, authenticated;

create or replace function public.platform_announcements() returns jsonb
  language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc), '[]') from (select * from announcements order by created_at desc limit 50) a);
end $$;

create or replace function public.platform_announce_save(p_id bigint, p_title text, p_body text, p_kind text, p_audience text,
  p_days int, p_active boolean) returns bigint
  language plpgsql security definer set search_path = public
as $$
declare t text := private.clean_text(regexp_replace(p_title, '\s+', ' ', 'g'), 80); b text := private.clean_text(p_body, 600); v bigint;
        e timestamptz := case when coalesce(p_days, 0) > 0 then now() + make_interval(days => least(p_days, 365)) end;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if t is null or length(t) < 2 then raise exception 'ANN_FIELDS'; end if;
  if p_kind not in ('new','info','warn') or p_audience not in ('all','admins') then raise exception 'ANN_FIELDS'; end if;
  if p_id is null then
    insert into announcements(title, body, kind, audience, active, ends_at) values (t, b, p_kind, p_audience, coalesce(p_active, true), e)
      returning id into v;
  else
    update announcements set title = t, body = b, kind = p_kind, audience = p_audience, active = coalesce(p_active, active),
           ends_at = case when p_days is null then ends_at else e end
     where id = p_id returning id into v;
    if v is null then raise exception 'Not found'; end if;
  end if;
  return v;
end $$;

-- what a signed-in user should see now (platform account and people without access see nothing)
create or replace function public.active_announcements() returns jsonb
  language sql stable security definer set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'body', a.body, 'kind', a.kind) order by a.starts_at desc), '[]')
    from announcements a
   where a.active and a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())
     and (a.audience = 'all' or public.app_role() = 'admin')
     and public.app_has_access()
     and coalesce((select code from companies where id = public.app_company()), '') <> 'injaz'
$$;

revoke all on function public.platform_announcements(), public.platform_announce_save(bigint,text,text,text,text,int,boolean),
  public.active_announcements() from public, anon;
grant execute on function public.platform_announcements(), public.platform_announce_save(bigint,text,text,text,text,int,boolean),
  public.active_announcements() to authenticated;

-- ───────── 7. morning digest + day-3 nudge ─────────
alter table public.companies add column if not exists nudged_at timestamptz;

create or replace function public.send_daily_ops() returns int
  language plpgsql security definer set search_path = public
as $$
declare r record; n int := 0; todo jsonb := private.todo_items(); inj uuid := (select id from companies where code = 'injaz');
begin
  -- day-3 nudge: trial companies 3+ days old (max 10 days) with no schedule yet, once per company
  for r in select c.id, c.name, private.co_mail_to(c.id) as to_
             from companies c join subscriptions s on s.company_id = c.id
            where s.status = 'trial' and c.status = 'active' and c.nudged_at is null and c.id is distinct from inj
              and c.created_at < now() - interval '3 days' and c.created_at > now() - interval '10 days'
              and not exists (select 1 from activities a where a.company_id = c.id and not coalesce(a.is_demo, false)) loop
    if r.to_ is not null then
      perform public.mail_send(jsonb_build_object('kind', 'trial_nudge', 'to', r.to_, 'company', r.name));
      update companies set nudged_at = now() where id = r.id;
      n := n + 1;
    end if;
  end loop;
  -- morning digest to the owner (only when there is something to do)
  if jsonb_array_length(todo) > 0 then
    perform public.mail_send(jsonb_build_object('kind', 'daily_digest', 'items', todo,
      'kpi', jsonb_build_object(
        'companies', (select count(*) from companies where id is distinct from inj),
        'trials', (select count(*) from subscriptions s where s.status = 'trial' and s.company_id is distinct from inj),
        'paid', (select count(*) from subscriptions s where s.status = 'active' and s.company_id is distinct from inj),
        'active7', (select count(distinct l.user_id) from login_log l join profiles p on p.id = l.user_id
                     where l.at > now() - interval '7 days' and p.company_id is distinct from inj))));
  end if;
  return n;
end $$;
revoke all on function public.send_daily_ops() from public, anon, authenticated;
do $$ begin
  perform cron.unschedule('injaz-daily-ops');
exception when others then null; end $$;
select cron.schedule('injaz-daily-ops', '0 6 * * *', 'select public.send_daily_ops()');
