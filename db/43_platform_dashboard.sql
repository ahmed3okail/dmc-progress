-- 43: subscriptions dashboard for the platform owner (2026-12-11, Ahmed: "اعملهم كلهم").
-- Run after db/42. Adds:
--   support_tickets + ticket_messages   (company admin opens, platform replies)
--   change_requests                     (more users / projects, upgrade, feature, quote)
--   quotations                          (pending price offers, platform only)
--   platform_dashboard()                (KPIs, never-signed-in accounts, usage per company, rush-time heat map)
--   platform_resend_login()             (new temporary password for an account that never signed in)
-- Every table is reached only through the security-definer functions below (no direct table access).

-- ───────── tables ─────────
create table if not exists public.support_tickets (
  id bigserial primary key,
  company_id uuid not null references public.companies(id) on delete cascade,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  subject text not null check (length(subject) between 3 and 150),
  priority text not null default 'normal' check (priority in ('normal','urgent')),
  status text not null default 'new' check (status in ('new','working','waiting','closed')),
  last_from text not null default 'customer' check (last_from in ('customer','platform')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists support_tickets_co on public.support_tickets(company_id, updated_at desc);

create table if not exists public.ticket_messages (
  id bigserial primary key,
  ticket_id bigint not null references public.support_tickets(id) on delete cascade,
  from_platform boolean not null default false,
  author uuid default auth.uid() references auth.users(id) on delete set null,
  body text not null check (length(body) between 1 and 3000),
  created_at timestamptz not null default now()
);
create index if not exists ticket_messages_t on public.ticket_messages(ticket_id, id);

create table if not exists public.change_requests (
  id bigserial primary key,
  company_id uuid not null references public.companies(id) on delete cascade,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  kind text not null check (kind in ('users','projects','activities','upgrade','feature','quote','other')),
  details text check (length(details) <= 1000),
  cur_val text check (length(cur_val) <= 60),
  new_val text check (length(new_val) <= 60),
  price_note text check (length(price_note) <= 120),
  status text not null default 'new' check (status in ('new','review','wait_pay','done','rejected')),
  reply text check (length(reply) <= 1000),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);
create index if not exists change_requests_co on public.change_requests(company_id, created_at desc);

create table if not exists public.quotations (
  id bigserial primary key,
  company_id uuid references public.companies(id) on delete set null,
  company_name text not null check (length(company_name) between 2 and 120),
  contact text check (length(contact) <= 160),
  plan text references public.plans(code),
  users int check (users is null or users between 1 and 100000),
  amount numeric(12,2) check (amount is null or amount >= 0),
  period text not null default 'year' check (period in ('month','year','once')),
  status text not null default 'draft' check (status in ('draft','sent','accepted','rejected')),
  note text check (length(note) <= 1000),
  change_request_id bigint references public.change_requests(id) on delete set null,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.support_tickets enable row level security;
alter table public.ticket_messages enable row level security;
alter table public.change_requests enable row level security;
alter table public.quotations enable row level security;
revoke all on public.support_tickets, public.ticket_messages, public.change_requests, public.quotations from public, anon, authenticated;
revoke all on sequence public.support_tickets_id_seq, public.ticket_messages_id_seq, public.change_requests_id_seq, public.quotations_id_seq
  from public, anon, authenticated;

-- ───────── helpers ─────────
create or replace function private.co_admin_check() returns uuid
  language plpgsql stable security definer set search_path = public
as $$
declare co uuid := public.app_company();
begin
  if co is null or public.app_role() is distinct from 'admin' then raise exception 'Only the company administrator can do this'; end if;
  return co;
end $$;
revoke all on function private.co_admin_check() from public, anon, authenticated;

-- where to e-mail a company: its contact e-mail, else the owner's real (non .local) e-mail
create or replace function private.co_mail_to(p_company uuid) returns text
  language sql stable security definer set search_path = public
as $$
  select coalesce(c.contact_email,
           (select u.email::text from auth.users u where u.id = c.owner_id and u.email not like '%.local'))
    from companies c where c.id = p_company
$$;
revoke all on function private.co_mail_to(uuid) from public, anon, authenticated;

create or replace function private.clean_text(p text, n int) returns text
  language sql immutable as $$ select nullif(left(trim(regexp_replace(coalesce(p,''), '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g')), n), '') $$;

-- ───────── company side ─────────
create or replace function public.company_ticket_open(p_subject text, p_body text, p_priority text default 'normal')
 returns bigint language plpgsql security definer set search_path = public
as $$
declare co uuid := private.co_admin_check(); s text := private.clean_text(regexp_replace(p_subject, '\s+', ' ', 'g'), 150);
        b text := private.clean_text(p_body, 3000); v bigint;
begin
  if s is null or length(s) < 3 or b is null then raise exception 'TICKET_FIELDS'; end if;
  if (select count(*) from support_tickets where company_id = co and status <> 'closed') >= 10 then raise exception 'TICKET_BUSY'; end if;
  if (select count(*) from support_tickets where company_id = co and created_at > now() - interval '1 hour') >= 5 then raise exception 'TICKET_BUSY'; end if;
  insert into support_tickets(company_id, subject, priority) values (co, s, case when p_priority = 'urgent' then 'urgent' else 'normal' end)
    returning id into v;
  insert into ticket_messages(ticket_id, body) values (v, b);
  perform public.mail_send(jsonb_build_object('kind', 'new_ticket', 'no', 'T-' || v, 'subject', s, 'body', left(b, 800),
    'urgent', p_priority = 'urgent', 'company', (select name from companies where id = co)));
  return v;
end $$;

create or replace function public.company_ticket_reply(p_id bigint, p_body text)
 returns void language plpgsql security definer set search_path = public
as $$
declare co uuid := private.co_admin_check(); b text := private.clean_text(p_body, 3000); t support_tickets;
begin
  select * into t from support_tickets where id = p_id and company_id = co;
  if t.id is null then raise exception 'Not found'; end if;
  if b is null then raise exception 'TICKET_FIELDS'; end if;
  if (select count(*) from ticket_messages m join support_tickets x on x.id = m.ticket_id
       where x.company_id = co and not m.from_platform and m.created_at > now() - interval '1 hour') >= 30 then raise exception 'TICKET_BUSY'; end if;
  insert into ticket_messages(ticket_id, body) values (p_id, b);
  update support_tickets set status = 'new', last_from = 'customer', updated_at = now() where id = p_id;
end $$;

create or replace function public.company_tickets()
 returns jsonb language sql stable security definer set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'subject', t.subject, 'priority', t.priority, 'status', t.status,
           'created_at', t.created_at, 'updated_at', t.updated_at,
           'msgs', (select coalesce(jsonb_agg(jsonb_build_object('p', m.from_platform, 'body', m.body, 'at', m.created_at) order by m.id), '[]')
                      from ticket_messages m where m.ticket_id = t.id)) order by t.updated_at desc), '[]')
    from support_tickets t where t.company_id = private.co_admin_check()
$$;

create or replace function public.company_change_request(p_kind text, p_details text, p_new text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare co uuid := private.co_admin_check(); v bigint; cur text; pl plans; d text := private.clean_text(p_details, 1000);
        nv text := private.clean_text(p_new, 60);
begin
  if p_kind not in ('users','projects','activities','upgrade','feature','quote','other') then raise exception 'Bad kind'; end if;
  if d is null and nv is null then raise exception 'CHANGE_FIELDS'; end if;
  if (select count(*) from change_requests where company_id = co and status in ('new','review','wait_pay')) >= 5 then raise exception 'CHANGE_BUSY'; end if;
  select p.* into pl from subscriptions s join plans p on p.code = s.plan where s.company_id = co;
  cur := case p_kind when 'users' then pl.max_users::text when 'projects' then pl.max_projects::text
                     when 'activities' then pl.max_activities::text when 'upgrade' then pl.code when 'quote' then pl.code end;
  insert into change_requests(company_id, kind, details, cur_val, new_val) values (co, p_kind, d, cur, nv) returning id into v;
  if p_kind = 'quote' then
    insert into quotations(company_id, company_name, contact, plan, users, status, note, change_request_id)
      select co, c.name, private.co_mail_to(co), 'enterprise', case when nv ~ '^\d{1,6}$' then nv::int end, 'draft', d, v
        from companies c where c.id = co;
  end if;
  perform public.mail_send(jsonb_build_object('kind', 'new_change', 'no', 'C-' || v, 'what', p_kind, 'details', coalesce(d, ''),
    'cur', coalesce(cur, ''), 'new', coalesce(nv, ''), 'company', (select name from companies where id = co)));
  return v;
end $$;

create or replace function public.company_change_requests()
 returns setof public.change_requests language sql stable security definer set search_path = public
as $$ select * from change_requests where company_id = private.co_admin_check() order by created_at desc limit 50 $$;

revoke all on function public.company_ticket_open(text,text,text), public.company_ticket_reply(bigint,text), public.company_tickets(),
  public.company_change_request(text,text,text), public.company_change_requests() from public, anon;
grant execute on function public.company_ticket_open(text,text,text), public.company_ticket_reply(bigint,text), public.company_tickets(),
  public.company_change_request(text,text,text), public.company_change_requests() to authenticated;

-- ───────── platform side ─────────
create or replace function public.platform_tickets()
 returns jsonb language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'company', c.name, 'code', c.code, 'subject', t.subject,
           'priority', t.priority, 'status', t.status, 'last_from', t.last_from, 'created_at', t.created_at, 'updated_at', t.updated_at,
           'msgs', (select coalesce(jsonb_agg(jsonb_build_object('p', m.from_platform, 'body', m.body, 'at', m.created_at) order by m.id), '[]')
                      from ticket_messages m where m.ticket_id = t.id))
           order by (t.status = 'closed'), (t.priority = 'urgent') desc, t.updated_at desc), '[]')
    from (select * from support_tickets where status <> 'closed' or updated_at > now() - interval '45 days' order by updated_at desc limit 300) t
    join companies c on c.id = t.company_id);
end $$;

create or replace function public.platform_ticket_reply(p_id bigint, p_body text, p_status text)
 returns void language plpgsql security definer set search_path = public, private
as $$
declare t support_tickets; b text := private.clean_text(p_body, 3000); to_ text;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  select * into t from support_tickets where id = p_id;
  if t.id is null then raise exception 'Not found'; end if;
  if p_status is not null and p_status not in ('new','working','waiting','closed') then raise exception 'Bad status'; end if;
  if b is not null then insert into ticket_messages(ticket_id, from_platform, body) values (p_id, true, b); end if;
  update support_tickets set status = coalesce(p_status, case when b is not null then 'waiting' else status end),
         last_from = case when b is not null then 'platform' else last_from end, updated_at = now() where id = p_id;
  to_ := private.co_mail_to(t.company_id);
  if b is not null and to_ is not null then
    perform public.mail_send(jsonb_build_object('kind', 'ticket_reply', 'to', to_, 'no', 'T-' || p_id, 'subject', t.subject,
      'body', b, 'closed', coalesce(p_status, '') = 'closed', 'company', (select name from companies where id = t.company_id)));
  end if;
end $$;

create or replace function public.platform_change_requests()
 returns table(id bigint, company_id uuid, company text, kind text, details text, cur_val text, new_val text, price_note text,
               status text, reply text, created_at timestamptz, decided_at timestamptz)
 language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query select r.id, r.company_id, c.name, r.kind, r.details, r.cur_val, r.new_val, r.price_note, r.status, r.reply, r.created_at, r.decided_at
    from change_requests r join companies c on c.id = r.company_id
   where r.status in ('new','review','wait_pay') or r.created_at > now() - interval '60 days'
   order by (r.status in ('done','rejected')), r.created_at desc limit 300;
end $$;

create or replace function public.platform_change_decide(p_id bigint, p_status text, p_reply text default null, p_price text default null)
 returns void language plpgsql security definer set search_path = public, private
as $$
declare r change_requests; to_ text; rp text := private.clean_text(p_reply, 1000);
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if p_status not in ('new','review','wait_pay','done','rejected') then raise exception 'Bad status'; end if;
  select * into r from change_requests where id = p_id;
  if r.id is null then raise exception 'Not found'; end if;
  update change_requests set status = p_status, reply = coalesce(rp, reply), price_note = coalesce(private.clean_text(p_price, 120), price_note),
         decided_at = now(), decided_by = auth.uid() where id = p_id;
  to_ := private.co_mail_to(r.company_id);
  if to_ is not null and (p_status is distinct from r.status or rp is not null) and p_status <> 'new' then
    perform public.mail_send(jsonb_build_object('kind', 'change_reply', 'to', to_, 'no', 'C-' || p_id, 'what', r.kind, 'status', p_status,
      'reply', coalesce(rp, r.reply, ''), 'price', coalesce(private.clean_text(p_price, 120), r.price_note, ''),
      'company', (select name from companies where id = r.company_id)));
  end if;
end $$;

create or replace function public.platform_quotes()
 returns setof public.quotations language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  return query select * from quotations where status in ('draft','sent') or updated_at > now() - interval '90 days'
    order by (status in ('accepted','rejected')), created_at desc limit 300;
end $$;

create or replace function public.platform_save_quote(p_id bigint, p_company uuid, p_company_name text, p_contact text, p_plan text,
  p_users int, p_amount numeric, p_period text, p_status text, p_note text)
 returns bigint language plpgsql security definer set search_path = public, private
as $$
declare v bigint := p_id; old quotations; nm text := private.clean_text(p_company_name, 120);
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if p_status not in ('draft','sent','accepted','rejected') or coalesce(p_period, 'year') not in ('month','year','once') then raise exception 'Bad status'; end if;
  if p_plan is not null and not exists (select 1 from plans where code = p_plan) then raise exception 'Unknown plan'; end if;
  if p_company is not null then select coalesce(nm, name) into nm from companies where id = p_company; end if;
  if nm is null or length(nm) < 2 then raise exception 'QUOTE_FIELDS'; end if;
  if p_amount is not null and p_amount < 0 then raise exception 'QUOTE_FIELDS'; end if;
  if v is null then
    insert into quotations(company_id, company_name, contact, plan, users, amount, period, status, note, sent_at)
      values (p_company, nm, private.clean_text(p_contact, 160), p_plan, p_users, p_amount, coalesce(p_period, 'year'), p_status,
              private.clean_text(p_note, 1000), case when p_status = 'sent' then now() end)
      returning id into v;
  else
    select * into old from quotations where id = v;
    if old.id is null then raise exception 'Not found'; end if;
    update quotations set company_id = p_company, company_name = nm, contact = private.clean_text(p_contact, 160), plan = p_plan,
           users = p_users, amount = p_amount, period = coalesce(p_period, 'year'), status = p_status, note = private.clean_text(p_note, 1000),
           sent_at = case when p_status = 'sent' and old.sent_at is null then now() else old.sent_at end, updated_at = now()
     where id = v;
    if old.change_request_id is not null and p_status in ('accepted','rejected') then
      update change_requests set status = case when p_status = 'accepted' then 'done' else 'rejected' end, decided_at = now(),
             decided_by = auth.uid() where id = old.change_request_id and status not in ('done','rejected');
    end if;
  end if;
  return v;
end $$;

-- people with access who never signed in, plus the numbers for the dashboard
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
                'last', (select max(usr.last_login) from usr where usr.company_id = c.id)) as x
                from companies c left join subscriptions s on s.company_id = c.id left join plans pl on pl.code = s.plan
               where c.id is distinct from inj) q),
    'heat', (select coalesce(jsonb_agg(jsonb_build_array(d, h, n)), '[]') from (
              select extract(dow from l.at at time zone 'Africa/Cairo')::int as d, extract(hour from l.at at time zone 'Africa/Cairo')::int as h,
                     count(*)::int as n
                from login_log l join usr on usr.id = l.user_id
               where l.at > now() - interval '30 days' group by 1, 2) z),
    'at', now()) into res;
  return res;
end $$;

-- a new temporary password for someone who never signed in (the platform resends the login)
create or replace function public.platform_resend_login(p_user uuid, p_password text)
 returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare u auth.users; p profiles; c companies; lg text;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if length(coalesce(p_password, '')) < 10 then raise exception 'Password too short'; end if;
  select * into u from auth.users where id = p_user;
  select * into p from profiles where id = p_user;
  if u.id is null or p.id is null then raise exception 'Not found'; end if;
  select * into c from companies where id = p.company_id;
  if c.code = 'injaz' then raise exception 'Not allowed'; end if;
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')),
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":true}'::jsonb, updated_at = now()
   where id = p_user;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
    values ('profiles', p_user::text, 'PASSWORD', null, jsonb_build_object('id', p_user, 'full_name', p.full_name, 'by', 'platform'), p.company_id);
  lg := case when u.email like '%@dmc.local' then split_part(u.email, '@', 1)
             when u.email like '%.local' then regexp_replace(u.email, '\.local$', '') else u.email end;
  return jsonb_build_object('email', u.email, 'login', lg, 'name', p.full_name, 'company', c.name, 'code', c.code,
    'to', case when u.email not like '%.local' then u.email::text when c.owner_id = p_user then c.contact_email end);
end $$;

revoke all on function public.platform_tickets(), public.platform_ticket_reply(bigint,text,text), public.platform_change_requests(),
  public.platform_change_decide(bigint,text,text,text), public.platform_quotes(),
  public.platform_save_quote(bigint,uuid,text,text,text,int,numeric,text,text,text), public.platform_dashboard(),
  public.platform_resend_login(uuid,text) from public, anon;
grant execute on function public.platform_tickets(), public.platform_ticket_reply(bigint,text,text), public.platform_change_requests(),
  public.platform_change_decide(bigint,text,text,text), public.platform_quotes(),
  public.platform_save_quote(bigint,uuid,text,text,text,int,numeric,text,text,text), public.platform_dashboard(),
  public.platform_resend_login(uuid,text) to authenticated;
