-- 48: fixes from the 2026-12-12 security review (Ahmed: "صلحهم كلهم").
-- Run in Supabase SQL Editor after db/47. Safe to run twice.
--  1. Only the company owner (or the platform) may change the company contact e-mail
--     (it receives the owner's password-reset link and the platform's "admin forgot the password" e-mail).
--  2. Chat read markers (chat_reads) and chat rooms are limited to the user's own company.
--  3. A company admin can only create logins of their own company (x@<own code>.local or a real e-mail),
--     and only while the company is writable. Same domain rule for the platform's first-admin accounts.
--  4. Trial requests from the public page: at most 3 a day from one address (when the client IP is known),
--     100 a day in total; the platform owner gets at most 30 "new trial" e-mails a day.
--  5. "Must change the temporary password" can no longer be switched off by the user without changing the password.
--  6. A company whose subscription ended is read-only for users too (only a user's own row stays editable).
--  7. Normal users read only id / code / name / status of their company (not the e-mail, phone, tax number).
--  +  Views run with the caller's rights (already so on the Injaz DB; makes a DB built from db/00 safe too).

begin;

-- ---------------------------------------------------------------- 1. contact e-mail: owner or platform only
create or replace function public.company_profile_save(p_name text, p_name_ar text, p_email text, p_phone text, p_city text, p_tax text)
 returns void language plpgsql security definer set search_path = public
as $$
declare co uuid := public.app_company();
        n text := private.clean_text(p_name, 120); na text := private.clean_text(p_name_ar, 120);
        e text := lower(nullif(trim(coalesce(p_email, '')), '')); ph text := private.clean_text(p_phone, 40);
        ci text := private.clean_text(p_city, 80); tx text := private.clean_text(p_tax, 40);
        c public.companies;
begin
  if auth.uid() is null or co is null or app_role() <> 'admin' then raise exception 'Not allowed'; end if;
  select * into c from public.companies where id = co;
  if n is null then raise exception 'CO_NAME'; end if;
  if e is not null and (e !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' or length(e) > 160) then raise exception 'BAD_EMAIL'; end if;
  if ph is not null and length(regexp_replace(ph, '\D', '', 'g')) < 8 then raise exception 'BAD_PHONE'; end if;
  if e is not null and e is distinct from lower(c.contact_email)
     and c.owner_id is distinct from auth.uid() and not public.is_platform_admin() then
    raise exception 'OWNER_ONLY_EMAIL';
  end if;
  update public.companies set name = n, name_ar = na, contact_email = coalesce(e, contact_email),
         phone = ph, city = ci, tax_id = tx where id = co;
end $$;
revoke all on function public.company_profile_save(text, text, text, text, text, text) from public, anon;
grant execute on function public.company_profile_save(text, text, text, text, text, text) to authenticated;

-- ---------------------------------------------------------------- 2. chat inside the company
create or replace function public.chat_room_visible(r text) returns boolean
  language sql stable security definer set search_path = public
as $$
  select app_has_access() and (
    r = 'general'
    or (r like 'proj:%'
        and exists (select 1 from public.projects pr where pr.id = substring(r from 6) and pr.company_id = public.app_company())
        and exists (select 1 from public.profiles p where p.id = auth.uid()
                     and (p.role::text in ('admin','pm','planner')
                          or exists (select 1 from public.project_members m where m.user_id = p.id and m.project_id::text = substring(r from 6)))))
    or (r like 'dm:%' and auth.uid()::text = any (string_to_array(substring(r from 4), ':')))
  );
$$;
revoke all on function public.chat_room_visible(text) from public, anon;
grant execute on function public.chat_room_visible(text) to authenticated;

-- someone's read marker is visible only when that someone is in my company
create or replace function public.chat_same_company(p_user uuid) returns boolean
  language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.profiles p where p.id = p_user and p.company_id = public.app_company()) $$;
revoke all on function public.chat_same_company(uuid) from public, anon;
grant execute on function public.chat_same_company(uuid) to authenticated;

drop policy if exists chat_reads_select on public.chat_reads;
create policy chat_reads_select on public.chat_reads for select to authenticated
  using (user_id = auth.uid() or (public.chat_room_visible(room) and public.chat_same_company(user_id)));

-- ---------------------------------------------------------------- 3. logins only in the own company
create or replace function private.login_domain_ok(p_email text, p_company uuid) returns boolean
  language sql stable security definer set search_path = public
as $$
  select p_email ~ '^[^@\s]+@[^@\s]+\.[a-z0-9-]{2,}$'
     and (p_email !~ '\.local$' or split_part(p_email, '@', 2) = (select code from public.companies where id = p_company) || '.local')
$$;
revoke all on function private.login_domain_ok(text, uuid) from public, anon, authenticated;

create or replace function public.admin_allow_signup(p_email text)
 returns void language plpgsql security definer set search_path = public, private
as $$
declare e text := lower(trim(coalesce(p_email, ''))); co uuid := public.app_company();
begin
  if app_role() is distinct from 'admin' or co is null then raise exception 'Only the administrator can create accounts'; end if;
  if not private.login_domain_ok(e, co) then raise exception 'LOGIN_OTHER_COMPANY'; end if;
  if not public.company_writable(co) then raise exception 'Subscription is not active'; end if;
  insert into private.signup_allow(email, created_by, expires_at, company_id, role)
    values (e, auth.uid(), now() + interval '10 minutes', co, null)
    on conflict (email) do update set created_by = excluded.created_by, expires_at = excluded.expires_at,
                                      company_id = excluded.company_id, role = excluded.role;
end $$;
revoke all on function public.admin_allow_signup(text) from public, anon;
grant execute on function public.admin_allow_signup(text) to authenticated;

create or replace function public.platform_allow_admin(p_company uuid, p_email text)
 returns void language plpgsql security definer set search_path = public, private
as $$
declare e text := lower(trim(coalesce(p_email, '')));
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if not exists (select 1 from companies where id = p_company) then raise exception 'Company not found'; end if;
  if not private.login_domain_ok(e, p_company) then raise exception 'LOGIN_OTHER_COMPANY'; end if;
  insert into private.signup_allow(email, created_by, expires_at, company_id, role)
    values (e, auth.uid(), now() + interval '10 minutes', p_company, 'admin')
    on conflict (email) do update set created_by = excluded.created_by, expires_at = excluded.expires_at,
                                      company_id = excluded.company_id, role = excluded.role;
end $$;
revoke all on function public.platform_allow_admin(uuid, text) from public, anon;
grant execute on function public.platform_allow_admin(uuid, text) to authenticated;

-- ---------------------------------------------------------------- 4. trial requests: per sender + total
alter table public.trial_requests add column if not exists src text;   -- sha256 of the sender's IP (never the IP itself)
create index if not exists trial_requests_src on public.trial_requests(src, created_at);

-- the caller's IP as the API gateway reports it (null when unknown, e.g. called from SQL)
create or replace function private.req_ip() returns text
  language plpgsql stable set search_path = public
as $$
declare h json;
begin
  begin h := nullif(current_setting('request.headers', true), '')::json; exception when others then return null; end;
  if h is null then return null; end if;
  return nullif(trim(coalesce(h->>'cf-connecting-ip', h->>'x-real-ip', '')), '');
end $$;
revoke all on function private.req_ip() from public, anon, authenticated;

create or replace function public.request_trial(p_company text, p_name text, p_email text, p_phone text default null)
 returns boolean language plpgsql security definer set search_path = public, extensions
as $$
declare e text := lower(trim(coalesce(p_email, ''))); ph text := nullif(trim(coalesce(p_phone, '')), '');
        ip text := private.req_ip(); v_src text;
begin
  p_company := regexp_replace(coalesce(p_company, ''), '[[:cntrl:]]+', ' ', 'g');
  p_name := regexp_replace(coalesce(p_name, ''), '[[:cntrl:]]+', ' ', 'g');
  if length(trim(coalesce(p_company, ''))) < 2 or length(trim(coalesce(p_name, ''))) < 2
     or e !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' or length(e) > 160 then
    raise exception 'TRIAL_FIELDS';
  end if;
  if ph is not null and (length(ph) > 40 or length(regexp_replace(ph, '[^0-9]', '', 'g')) < 8) then raise exception 'TRIAL_FIELDS'; end if;
  if exists (select 1 from trial_requests where lower(email) = e and created_at > now() - interval '1 day') then return true; end if;
  if ip is not null then
    v_src := encode(extensions.digest(ip, 'sha256'), 'hex');
    if (select count(*) from trial_requests where src = v_src and created_at > now() - interval '1 day') >= 3 then
      raise exception 'TRIAL_BUSY';
    end if;
  end if;
  if (select count(*) from trial_requests where created_at > now() - interval '1 day') >= 100 then raise exception 'TRIAL_BUSY'; end if;
  insert into trial_requests(company_name, contact_name, email, contact, src)
    values (left(trim(p_company), 120), left(trim(p_name), 120), e, ph, v_src);
  return true;
end $$;
revoke all on function public.request_trial(text, text, text, text) from public;
grant execute on function public.request_trial(text, text, text, text) to anon, authenticated;

create or replace function public.trial_request_mail() returns trigger
  language plpgsql security definer set search_path = public
as $$
begin
  if (select count(*) from public.trial_requests where created_at > now() - interval '1 day') > 30 then return new; end if;
  perform public.mail_send(jsonb_build_object('kind', 'new_trial', 'company', new.company_name, 'name', new.contact_name,
                                              'email', new.email, 'phone', new.contact));
  return new;
end $$;
revoke all on function public.trial_request_mail() from public, anon, authenticated;

-- ---------------------------------------------------------------- 5. temporary password stays until it is changed
-- private.temp_pw keeps the password hash that was handed out as temporary. While the account still has that
-- hash, the temp_pw flag cannot be switched off; once the password is different, the flag clears by itself.
create table if not exists private.temp_pw(
  user_id uuid primary key references auth.users(id) on delete cascade,
  enc text not null,
  at timestamptz not null default now());
revoke all on private.temp_pw from public, anon, authenticated;
insert into private.temp_pw(user_id, enc)
  select id, encrypted_password from auth.users
   where raw_user_meta_data->>'temp_pw' = 'true' and encrypted_password is not null
  on conflict (user_id) do nothing;

-- new account created with a temporary password (Add user / Excel / platform first admin)
create or replace function private.temp_pw_new() returns trigger
  language plpgsql security definer set search_path = public, private
as $$
begin
  if new.raw_user_meta_data->>'temp_pw' = 'true' and new.encrypted_password is not null then
    insert into private.temp_pw(user_id, enc) values (new.id, new.encrypted_password)
      on conflict (user_id) do update set enc = excluded.enc, at = now();
  end if;
  return null;
end $$;
revoke all on function private.temp_pw_new() from public, anon, authenticated;
drop trigger if exists z_temp_pw_new on auth.users;
create trigger z_temp_pw_new after insert on auth.users for each row execute function private.temp_pw_new();

create or replace function private.temp_pw_guard() returns trigger
  language plpgsql security definer set search_path = public, private
as $$
declare r text;
begin
  select enc into r from private.temp_pw where user_id = new.id;
  if r is null then return new; end if;
  if new.encrypted_password is distinct from r then
    -- the password is no longer the temporary one
    new.raw_user_meta_data := coalesce(new.raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":false}'::jsonb;
    delete from private.temp_pw where user_id = new.id;
  elsif coalesce(new.raw_user_meta_data->>'temp_pw', '') <> 'true' then
    new.raw_user_meta_data := coalesce(new.raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":true}'::jsonb;
  end if;
  return new;
end $$;
revoke all on function private.temp_pw_guard() from public, anon, authenticated;
drop trigger if exists z_temp_pw_guard on auth.users;
create trigger z_temp_pw_guard before update on auth.users for each row execute function private.temp_pw_guard();

-- the functions that hand out a password record it first (temporary) or forget it (permanent)
create or replace function private.temp_pw_set(p_user uuid, p_enc text, p_temp boolean) returns void
  language plpgsql security definer set search_path = public, private
as $$
begin
  if p_temp then
    insert into private.temp_pw(user_id, enc) values (p_user, p_enc) on conflict (user_id) do update set enc = excluded.enc, at = now();
  else
    delete from private.temp_pw where user_id = p_user;
  end if;
end $$;
revoke all on function private.temp_pw_set(uuid, text, boolean) from public, anon, authenticated;

create or replace function public.admin_set_password(p_user uuid, p_password text, p_keep boolean default false)
 returns void language plpgsql security definer set search_path = public, extensions, auth
as $$
declare tc uuid := (select company_id from public.profiles where id = p_user); v_enc text; v_temp boolean;
begin
  if not (public.is_platform_admin()
          or (app_role() = 'admin' and tc = public.app_company()
              and exists (select 1 from public.companies where id = tc and owner_id = auth.uid()))) then
    raise exception 'Only the primary administrator can reset passwords';
  end if;
  if p_password is null or length(p_password) < 10 then
    raise exception 'Password must be at least 10 characters';
  end if;
  if not exists (select 1 from auth.users where id = p_user) then raise exception 'User not found'; end if;
  v_enc := extensions.crypt(p_password, extensions.gen_salt('bf'));
  v_temp := p_user is distinct from auth.uid() and not coalesce(p_keep, false);
  perform private.temp_pw_set(p_user, v_enc, v_temp);
  update auth.users set encrypted_password = v_enc, updated_at = now(),
         raw_user_meta_data = case when p_user is distinct from auth.uid()
                                   then coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('temp_pw', v_temp)
                                   else raw_user_meta_data end
   where id = p_user;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('profiles', p_user::text, 'PASSWORD', null,
          jsonb_build_object('id', p_user, 'full_name', (select full_name from public.profiles where id = p_user)), tc);
end $$;
revoke all on function public.admin_set_password(uuid, text, boolean) from public, anon;
grant execute on function public.admin_set_password(uuid, text, boolean) to authenticated;

create or replace function public.platform_reset_admin(p_company uuid, p_password text)
 returns jsonb language plpgsql security definer set search_path = public, extensions, auth
as $$
declare v_co public.companies; v_uid uuid; v_mail text; v_enc text;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if p_password is null or length(p_password) < 10 then raise exception 'Password must be at least 10 characters'; end if;
  select * into v_co from public.companies where id = p_company;
  if not found then raise exception 'Company not found'; end if;
  v_uid := v_co.owner_id;
  if v_uid is null then
    select id into v_uid from public.profiles where company_id = p_company and role = 'admin' and active
     order by created_at limit 1;
  end if;
  if v_uid is null then raise exception 'NO_ADMIN'; end if;
  v_enc := extensions.crypt(p_password, extensions.gen_salt('bf'));
  perform private.temp_pw_set(v_uid, v_enc, true);
  update auth.users set encrypted_password = v_enc,
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":true}'::jsonb, updated_at = now()
   where id = v_uid returning email into v_mail;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('profiles', v_uid::text, 'PASSWORD', null,
          jsonb_build_object('id', v_uid, 'by', 'platform', 'full_name', (select full_name from public.profiles where id = v_uid)), p_company);
  return jsonb_build_object('email', v_mail, 'to', v_co.contact_email, 'company', v_co.name, 'code', v_co.code,
                            'name', (select full_name from public.profiles where id = v_uid));
end $$;
revoke all on function public.platform_reset_admin(uuid, text) from public, anon;
grant execute on function public.platform_reset_admin(uuid, text) to authenticated;

create or replace function public.platform_resend_login(p_user uuid, p_password text)
 returns jsonb language plpgsql security definer set search_path = public, extensions
as $$
declare u auth.users; p profiles; c companies; lg text; v_enc text;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  if length(coalesce(p_password, '')) < 10 then raise exception 'Password too short'; end if;
  select * into u from auth.users where id = p_user;
  select * into p from profiles where id = p_user;
  if u.id is null or p.id is null then raise exception 'Not found'; end if;
  select * into c from companies where id = p.company_id;
  if c.code = 'injaz' then raise exception 'Not allowed'; end if;
  v_enc := extensions.crypt(p_password, extensions.gen_salt('bf'));
  perform private.temp_pw_set(p_user, v_enc, true);
  update auth.users set encrypted_password = v_enc,
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":true}'::jsonb, updated_at = now()
   where id = p_user;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
    values ('profiles', p_user::text, 'PASSWORD', null, jsonb_build_object('id', p_user, 'full_name', p.full_name, 'by', 'platform'), p.company_id);
  lg := case when u.email like '%@dmc.local' then split_part(u.email, '@', 1)
             when u.email like '%.local' then regexp_replace(u.email, '\.local$', '') else u.email end;
  return jsonb_build_object('email', u.email, 'login', lg, 'name', p.full_name, 'company', c.name, 'code', c.code,
    'to', case when u.email not like '%.local' then u.email::text when c.owner_id = p_user then c.contact_email end);
end $$;
revoke all on function public.platform_resend_login(uuid, text) from public, anon;
grant execute on function public.platform_resend_login(uuid, text) to authenticated;

-- ---------------------------------------------------------------- 6. expired company: users read-only too
drop policy if exists co_sub_upd on public.profiles;
create policy co_sub_upd on public.profiles as restrictive for update to authenticated
  using (id = auth.uid() or public.company_writable(company_id));

-- ---------------------------------------------------------------- 7. company row: only the basics for everyone
revoke select on public.companies from authenticated;
grant select (id, code, name, name_ar, status, created_at) on public.companies to authenticated;

-- ---------------------------------------------------------------- + views with the caller's rights
alter view public.v_activity_progress set (security_invoker = true);
alter view public.v_project_progress set (security_invoker = true);

commit;
