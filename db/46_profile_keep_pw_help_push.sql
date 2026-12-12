-- db/46 (2026-12-12, Ahmed): company profile, permanent password option, team -> admin messages reach the admin
-- Run in SQL Editor after db/45. Safe to run twice.

-- 1) Company profile fields + read / save for the company admin
alter table public.companies add column if not exists phone text check (length(phone) <= 40);
alter table public.companies add column if not exists city text check (length(city) <= 80);
alter table public.companies add column if not exists tax_id text check (length(tax_id) <= 40);

create or replace function public.company_profile()
 returns jsonb language plpgsql stable security definer set search_path = public
as $$
declare co uuid := public.app_company(); r jsonb;
begin
  if auth.uid() is null or co is null or app_role() <> 'admin' then raise exception 'Not allowed'; end if;
  select jsonb_build_object('name', c.name, 'name_ar', c.name_ar, 'code', c.code, 'email', c.contact_email,
           'phone', c.phone, 'city', c.city, 'tax_id', c.tax_id,
           'projects', (select count(*) from public.projects p where p.company_id = co and coalesce(p.is_demo, false) = false),
           'users', (select count(*) from public.profiles u where u.company_id = co and u.active and u.id <> auth.uid()),
           'members', (select count(*) from public.project_members m where m.company_id = co))
    into r from public.companies c where c.id = co;
  return r;
end $$;

create or replace function public.company_profile_save(p_name text, p_name_ar text, p_email text, p_phone text, p_city text, p_tax text)
 returns void language plpgsql security definer set search_path = public
as $$
declare co uuid := public.app_company();
        n text := private.clean_text(p_name, 120); na text := private.clean_text(p_name_ar, 120);
        e text := lower(nullif(trim(coalesce(p_email, '')), '')); ph text := private.clean_text(p_phone, 40);
        ci text := private.clean_text(p_city, 80); tx text := private.clean_text(p_tax, 40);
begin
  if auth.uid() is null or co is null or app_role() <> 'admin' then raise exception 'Not allowed'; end if;
  if n is null then raise exception 'CO_NAME'; end if;
  if e is not null and (e !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' or length(e) > 160) then raise exception 'BAD_EMAIL'; end if;
  if ph is not null and length(regexp_replace(ph, '\D', '', 'g')) < 8 then raise exception 'BAD_PHONE'; end if;
  update public.companies set name = n, name_ar = na, contact_email = coalesce(e, contact_email),
         phone = ph, city = ci, tax_id = tx where id = co;
end $$;

revoke all on function public.company_profile() from public, anon;
revoke all on function public.company_profile_save(text, text, text, text, text, text) from public, anon;
grant execute on function public.company_profile() to authenticated;
grant execute on function public.company_profile_save(text, text, text, text, text, text) to authenticated;

-- 2) admin_set_password: optional permanent password (p_keep = true -> no forced change at first sign-in)
drop function if exists public.admin_set_password(uuid, text);
create or replace function public.admin_set_password(p_user uuid, p_password text, p_keep boolean default false)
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
                                   then coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('temp_pw', not coalesce(p_keep, false))
                                   else raw_user_meta_data end
   where id = p_user;
  if not found then raise exception 'User not found'; end if;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('profiles', p_user::text, 'PASSWORD', null,
          jsonb_build_object('id', p_user, 'full_name', (select full_name from public.profiles where id = p_user)), tc);
end $$;
revoke all on function public.admin_set_password(uuid, text, boolean) from public, anon;
grant execute on function public.admin_set_password(uuid, text, boolean) to authenticated;

-- 3) Team -> admin messages: e-mail again when the same request is repeated (at most every 30 min),
--    and a phone notification to the company admins (push trigger below)
alter table public.help_requests add column if not exists mailed_at timestamptz;

create or replace function public.user_help_request(p_kind text, p_note text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare u uuid := auth.uid(); co uuid; k text := case when p_kind = 'no_project' then 'no_project' else 'other' end;
        n text := private.clean_text(p_note, 1000); v bigint; nm text; em text; last timestamptz;
begin
  if u is null then raise exception 'Not signed in'; end if;
  select company_id, coalesce(nullif(full_name, ''), email) into co, nm from profiles where id = u;
  if co is null then raise exception 'No company'; end if;
  if k = 'other' and n is null then raise exception 'HELP_FIELDS'; end if;
  if (select count(*) from help_requests where user_id = u and created_at > now() - interval '1 day') >= 5 then raise exception 'HELP_BUSY'; end if;
  if (select count(*) from help_requests where company_id = co and created_at > now() - interval '1 hour') >= 30 then raise exception 'HELP_BUSY'; end if;
  if k = 'no_project' then
    select id, mailed_at into v, last from help_requests where user_id = u and kind = 'no_project' and status = 'open' limit 1;
    if v is not null then
      if last is not null and last > now() - interval '30 minutes' then
        update help_requests set note = coalesce(n, note) where id = v;   -- too soon: no new mail / push
        return v;
      end if;
      update help_requests set note = coalesce(n, note), created_at = now() where id = v;
    end if;
  end if;
  if v is null then
    insert into help_requests(company_id, user_id, kind, note) values (co, u, k, n) returning id into v;
  end if;
  em := private.co_mail_to(co);
  if em is not null then
    perform public.mail_send(jsonb_build_object('kind', 'user_help', 'to', em, 'what', k, 'name', nm,
      'login', (select email::text from auth.users where id = u), 'note', coalesce(n, ''),
      'company', (select name from companies where id = co)));
  end if;
  update help_requests set mailed_at = now() where id = v;
  return v;
end $$;
revoke all on function public.user_help_request(text, text) from public, anon;
grant execute on function public.user_help_request(text, text) to authenticated;

drop trigger if exists trg_push_help on public.help_requests;
create trigger trg_push_help after insert or update of created_at on public.help_requests
  for each row execute function public.push_notify();
