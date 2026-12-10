-- 37_security_low_fixes.sql — low-severity findings from the 2026-12-02 security review (v2).
-- Run once in the SQL Editor (test DB first). Safe to re-run.
--   ق1 site photos: read / upload only for photos of projects the user can see
--   ق2 site-photos bucket: 10 MB per file, images only
--   ق3 inspection requests: project always = the activity's project; activity can't be moved
--   ق4 notifications: sender role and time set by the server, note ≤ 1000 chars;
--      engineers may only tick "done" (they can no longer edit the text)
--   ق5 admin_set_password: at least 10 characters

-- ---------- ق1 + ق2: storage ----------
-- Photo path = <activity id>/<update id>/<photo id>.jpg → project of the first folder.
create or replace function public.photo_project_ok(p_name text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select can_see_project(a.project_id) from activities a
                    where a.id = split_part(p_name, '/', 1)), false)
$$;
revoke all on function public.photo_project_ok(text) from public, anon;
grant execute on function public.photo_project_ok(text) to authenticated;

drop policy if exists sp_read on storage.objects;
create policy sp_read on storage.objects for select to authenticated
  using (bucket_id = 'site-photos' and app_has_access() and public.photo_project_ok(name));

drop policy if exists sp_write on storage.objects;
create policy sp_write on storage.objects for insert to authenticated
  with check (bucket_id = 'site-photos' and app_has_access() and public.photo_project_ok(name));

drop policy if exists sp_update on storage.objects;
create policy sp_update on storage.objects for update to authenticated
  using (bucket_id = 'site-photos'
         and ((owner = auth.uid()) or (owner_id = (auth.uid())::text) or (app_role() = 'admin'::app_role)))
  with check (bucket_id = 'site-photos' and public.photo_project_ok(name));

update storage.buckets
   set file_size_limit = 10485760,
       allowed_mime_types = array['image/jpeg','image/png','image/webp','image/heic','image/heif']
 where id = 'site-photos';

-- ---------- ق3: inspection requests ----------
create or replace function public.ir_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare pid text;
begin
  if tg_op = 'UPDATE' and app_role() is distinct from 'admin'::app_role then
    if new.activity_id is distinct from old.activity_id then
      raise exception 'The activity of an inspection request cannot be changed';
    end if;
    new.ir_no := old.ir_no; new.created_by := old.created_by; new.created_at := old.created_at;
    new.is_demo := old.is_demo;
  end if;
  select project_id into pid from activities where id = new.activity_id;
  if pid is null then raise exception 'Activity not found'; end if;
  new.project_id := pid;
  if tg_op = 'INSERT' and app_role() is distinct from 'admin'::app_role then
    new.created_by := auth.uid(); new.is_demo := false;
  end if;
  return new;
end $$;
revoke all on function public.ir_guard() from public, anon, authenticated;
drop trigger if exists trg_ir_guard on public.inspection_requests;
create trigger trg_ir_guard before insert or update on public.inspection_requests
  for each row execute function public.ir_guard();

-- ---------- ق4: notifications ----------
create or replace function public.notif_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare r app_role := app_role();
begin
  if r = 'admin'::app_role then return new; end if;
  if tg_op = 'INSERT' then
    new.from_role := case r when 'cm' then 'CM' when 'planner' then 'PL' when 'qc' then 'QC' else new.from_role end;
    new.note := left(coalesce(new.note, ''), 1000);
    new.created_at := now();
    new.done := false;
    return new;
  end if;
  -- UPDATE by anyone but admin: only "done" can change
  new.id := old.id; new.to_discipline := old.to_discipline; new.from_role := old.from_role; new.type := old.type;
  new.activity_ids := old.activity_ids; new.from_pct := old.from_pct; new.to_pct := old.to_pct;
  new.from_qty := old.from_qty; new.to_qty := old.to_qty; new.note := old.note; new.created_at := old.created_at;
  return new;
end $$;
revoke all on function public.notif_guard() from public, anon, authenticated;
drop trigger if exists trg_notif_guard on public.notifications;
create trigger trg_notif_guard before insert or update on public.notifications
  for each row execute function public.notif_guard();

-- ---------- ق5: password length ----------
create or replace function public.admin_set_password(p_user uuid, p_password text)
returns void language plpgsql security definer set search_path to 'public', 'extensions', 'auth' as $function$
begin
  if app_role() is distinct from 'admin'
     or (select email from auth.users where id = auth.uid()) is distinct from 'admin@dmc.local' then
    raise exception 'Only the primary administrator can reset passwords';
  end if;
  if p_password is null or length(p_password) < 10 then
    raise exception 'Password must be at least 10 characters';
  end if;
  update auth.users
     set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')),
         updated_at = now()
   where id = p_user;
  if not found then raise exception 'User not found'; end if;
  insert into public.audit_log(table_name, row_id, action, old_row, new_row)
  values ('profiles', p_user::text, 'PASSWORD', null,
          jsonb_build_object('id', p_user, 'full_name', (select full_name from public.profiles where id = p_user)));
end $function$;
