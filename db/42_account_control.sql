-- db/42_account_control.sql — account control (2026-12-11, Ahmed chose "all + wizard + Excel")
-- Run in Supabase SQL Editor on the v2 test project AFTER db/41.
-- 1) platform_reset_admin: the platform owner gives a company's admin a new temporary password
--    (forced change at next sign-in); returns the login + contact e-mail so the app can e-mail it.
-- 2) admin_set_password: same rules as db/38, and a password set for SOMEONE ELSE is temporary
--    (they must choose their own at next sign-in).
-- 3) Forgot password: request_password_reset(login) (anon) e-mails a one-time link (30 min) to the
--    account's real e-mail, or to the company contact e-mail when the account is the company owner.
--    Always returns nothing (does not tell whether the account exists). reset_password_token(token, pw)
--    (anon) sets the new password with that link. Tokens are stored hashed (sha256).

-- 1 ------------------------------------------------------------------------------------------
create or replace function public.platform_reset_admin(p_company uuid, p_password text)
 returns jsonb language plpgsql security definer set search_path = public, extensions, auth
as $$
declare v_co public.companies; v_uid uuid; v_mail text;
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
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')),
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

-- 2 ------------------------------------------------------------------------------------------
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
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at = now(),
         raw_user_meta_data = case when p_user is distinct from auth.uid()
                                   then coalesce(raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":true}'::jsonb
                                   else raw_user_meta_data end
   where id = p_user;
  if not found then raise exception 'User not found'; end if;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('profiles', p_user::text, 'PASSWORD', null,
          jsonb_build_object('id', p_user, 'full_name', (select full_name from public.profiles where id = p_user)), tc);
end $$;

-- 3 ------------------------------------------------------------------------------------------
create table if not exists private.pw_resets(
  id bigserial primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  token_hash text not null unique,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_at timestamptz
);
create index if not exists pw_resets_user on private.pw_resets(user_id, created_at);
revoke all on private.pw_resets from public, anon, authenticated;

-- same rule as the app's mkEmail: "ahmed" = ahmed@dmc.local, "ahmed@acme" = ahmed@acme.local, a real e-mail as typed
create or replace function private.login_email(p text) returns text language sql immutable as $$
  select case
    when v = '' then ''
    when position('@' in v) = 0 then regexp_replace(v, '\s+', '.', 'g') || '@dmc.local'
    when split_part(v, '@', 2) !~ '\.' then regexp_replace(split_part(v, '@', 1), '\s+', '.', 'g') || '@' || split_part(v, '@', 2) || '.local'
    else v end
  from (select lower(trim(coalesce(p, ''))) as v) x
$$;

create or replace function public.request_password_reset(p_login text, p_lang text default 'ar')
 returns void language plpgsql security definer set search_path = public, private, extensions, auth
as $$
declare v_email text; v_uid uuid; v_name text; v_co uuid; v_to text; v_tok text; v_login text;
begin
  if p_login is null or length(p_login) > 160 then return; end if;
  v_email := private.login_email(p_login);
  if v_email = '' then return; end if;
  select u.id, p.full_name, p.company_id into v_uid, v_name, v_co
    from auth.users u join public.profiles p on p.id = u.id
   where lower(u.email) = v_email and coalesce(p.active, true);
  if v_uid is null then return; end if;
  -- where the link goes: the account's own real e-mail, else the company contact e-mail (company owner only)
  v_to := case when v_email !~ '\.local$' then v_email end;
  if v_to is null then
    select nullif(trim(contact_email), '') into v_to from public.companies where id = v_co and owner_id = v_uid;
  end if;
  if v_to is null then return; end if;
  -- limits: 3 links per account per hour, 60 per hour in total
  if (select count(*) from private.pw_resets where user_id = v_uid and created_at > now() - interval '1 hour') >= 3 then return; end if;
  if (select count(*) from private.pw_resets where created_at > now() - interval '1 hour') >= 60 then return; end if;
  v_tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into private.pw_resets(user_id, token_hash, expires_at)
    values (v_uid, encode(extensions.digest(v_tok, 'sha256'), 'hex'), now() + interval '30 minutes');
  v_login := regexp_replace(regexp_replace(v_email, '@dmc\.local$', ''), '\.local$', '');
  perform public.mail_send(jsonb_build_object('kind', 'pw_reset', 'to', v_to, 'token', v_tok, 'name', v_name,
                                              'login', v_login, 'lang', case when p_lang = 'en' then 'en' else 'ar' end));
end $$;
revoke all on function public.request_password_reset(text, text) from public;
grant execute on function public.request_password_reset(text, text) to anon, authenticated;

create or replace function public.reset_password_token(p_token text, p_password text)
 returns text language plpgsql security definer set search_path = public, private, extensions, auth
as $$
declare r private.pw_resets; v_mail text;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{48}$' then raise exception 'RESET_BAD'; end if;
  select * into r from private.pw_resets
   where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and used_at is null and expires_at > now()
   for update;
  if not found then raise exception 'RESET_BAD'; end if;
  if p_password is null or length(p_password) < 10 then raise exception 'Password must be at least 10 characters'; end if;
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')),
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || '{"temp_pw":false}'::jsonb, updated_at = now()
   where id = r.user_id returning email into v_mail;
  update private.pw_resets set used_at = now() where user_id = r.user_id and used_at is null;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('profiles', r.user_id::text, 'PASSWORD', null, jsonb_build_object('id', r.user_id, 'by', 'reset_link'),
          (select company_id from public.profiles where id = r.user_id));
  -- the login name to show on the screen after the change
  return regexp_replace(regexp_replace(lower(v_mail), '@dmc\.local$', ''), '\.local$', '');
end $$;
revoke all on function public.reset_password_token(text, text) from public;
grant execute on function public.reset_password_token(text, text) to anon, authenticated;
