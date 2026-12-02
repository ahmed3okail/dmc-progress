-- 36: security fixes from the 2026-12-02 review (v2 test DB first; apply to live when releasing v2).
-- Run the whole file once in the SQL Editor. Safe to run again (create or replace / if not exists).
--
-- H2 + M1  progress_updates trigger: each role can change only its own fields.
--          · site engineer: must be a member of the activity's project to edit (was: any project);
--            cannot change who made the update, its source, created time, previous update, or any review field;
--            a new update always gets source 'user', no review fields, and only "saved / submitted" log events.
--          · CM / Planning: cannot move an update to another activity, change who made it, its source or created time;
--            the "original" values of an adjustment are always the engineer's own values (not typed by the CM).
--          · the log (history) can only grow, and each role can only add its own kind of events.
-- M2       projects can be deleted only by the admin (restrictive policy, like db/28 for activities).
-- M3       push notifications only for users who have access (bare sign-ups can't subscribe).
-- M5       the AI assistant's voice has its own daily limit per user (assistant_take_tts).

-- ── helper: keep the old log and add only the allowed new events ─────────────────────────────
create or replace function public.pu_log_merge(p_old jsonb, p_new jsonb, p_allowed text[])
returns jsonb language plpgsql immutable set search_path = public as $$
declare o jsonb := coalesce(p_old, '[]'::jsonb); n jsonb := coalesce(p_new, '[]'::jsonb);
        lo int; ln int; i int; add jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(o) <> 'array' then o := '[]'::jsonb; end if;
  if jsonb_typeof(n) <> 'array' then return o; end if;
  lo := jsonb_array_length(o); ln := jsonb_array_length(n);
  if ln < lo then return o; end if;
  for i in 0 .. lo - 1 loop
    if (n -> i) is distinct from (o -> i) then return o; end if;   -- history was rewritten → keep the old one
  end loop;
  for i in lo .. ln - 1 loop
    if jsonb_typeof(n -> i) = 'object' and (n -> i ->> 'ev') = any (p_allowed) then add := add || jsonb_build_array(n -> i); end if;
  end loop;
  return o || add;
end $$;
revoke all on function public.pu_log_merge(jsonb, jsonb, text[]) from public, anon, authenticated;

-- ── the workflow trigger (same rules as before + the locks above) ────────────────────────────
create or replace function public.enforce_update_workflow()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare r app_role := app_role(); d discipline := app_discipline();
        need_cm boolean := coalesce((select (value)::text::boolean from app_settings where key='require_cm'), true);
        a_disc discipline; a_proj text;
begin
  if r is null then raise exception 'No active profile for this user'; end if;
  new.updated_at := now();
  if r = 'admin' then return new; end if;

  if tg_op = 'INSERT' then
    if r = 'planner' and new.source = 'opening' then
      if new.status <> 'approved' then raise exception 'Opening balance must be approved'; end if;
      select discipline, project_id into a_disc, a_proj from activities where id = new.activity_id;
      if a_proj is null then raise exception 'Activity not found'; end if;
      if not can_see_project(a_proj) then raise exception 'You are not a member of this project'; end if;
      if exists (select 1 from progress_updates where activity_id = new.activity_id and status = 'approved') then
        raise exception 'Activity already has approved progress'; end if;
      new.discipline := a_disc;
      new.by_user := auth.uid();
      new.reviewer_user := auth.uid();
      new.reviewer_role := 'PL';
      new.reviewed_at := coalesce(new.reviewed_at, now());
      new.log := pu_log_merge('[]'::jsonb, new.log, array['approved']);
      return new;
    end if;
    if r <> 'site' then raise exception 'Only site engineers create updates'; end if;
    if d is null then raise exception 'Your account has no discipline yet — ask the administrator'; end if;
    if new.discipline is distinct from d then raise exception 'Discipline mismatch'; end if;
    if new.status not in ('draft','submitted') then raise exception 'New updates must be draft or submitted'; end if;
    select discipline, project_id into a_disc, a_proj from activities where id = new.activity_id;
    if a_disc is distinct from d then raise exception 'Activity not assigned to your discipline'; end if;
    if not can_see_project(a_proj) then raise exception 'You are not a member of this project'; end if;
    new.by_user := auth.uid();
    new.source := 'user';
    -- no review fields on a new update
    new.cm_at := null; new.cm_by := null; new.cm_comment := '';
    new.orig_pct := null; new.orig_qty := null; new.adj_at := null; new.adj_note := '';
    new.reviewed_at := null; new.reviewer_role := null; new.reviewer_user := null; new.review_comment := '';
    -- created time: offline updates can be a few days old, never in the future
    if new.created_at is null or new.created_at > now() + interval '5 minutes' or new.created_at < now() - interval '30 days' then
      new.created_at := now(); end if;
    -- "previous update" must be an update of the same activity
    if new.prev_id is not null and not exists (select 1 from progress_updates p where p.id = new.prev_id and p.activity_id = new.activity_id) then
      new.prev_id := null; end if;
    new.log := pu_log_merge('[]'::jsonb, new.log, array['saved','submitted']);
    return new;
  end if;

  if old.status = 'approved' then raise exception 'Approved updates cannot be changed'; end if;

  -- nobody but the admin changes what the update is about or who made it
  if new.activity_id is distinct from old.activity_id or new.discipline is distinct from old.discipline then
    raise exception 'Activity and discipline cannot change'; end if;
  new.by_user := old.by_user;
  new.source := old.source;
  new.created_at := old.created_at;
  new.prev_id := old.prev_id;
  a_proj := (select project_id from activities where id = old.activity_id);

  if r = 'site' then
    if d is null or old.discipline is distinct from d then raise exception 'Not your update'; end if;
    if not can_see_project(a_proj) then raise exception 'You are not a member of this project'; end if;
    if not ((old.status = 'draft' and new.status in ('draft','submitted'))
         or (old.status = 'submitted' and new.status = 'draft')) then
      raise exception 'Site engineer cannot move % → %', old.status, new.status; end if;
    -- review fields are read-only for the engineer
    new.cm_at := old.cm_at; new.cm_by := old.cm_by; new.cm_comment := old.cm_comment;
    new.orig_pct := old.orig_pct; new.orig_qty := old.orig_qty; new.adj_at := old.adj_at; new.adj_note := old.adj_note;
    new.reviewed_at := old.reviewed_at; new.reviewer_role := old.reviewer_role; new.reviewer_user := old.reviewer_user;
    new.review_comment := old.review_comment;
    new.log := pu_log_merge(old.log, new.log, array['saved','submitted','withdrawn']);
    return new;
  end if;

  if r = 'cm' then
    if not can_see_project(a_proj) then raise exception 'You are not a member of this project'; end if;
    if not (old.status = 'submitted' and new.status in ('endorsed','returned')) then
      raise exception 'Construction Manager can only act on submitted updates'; end if;
    if (new.pct is distinct from old.pct or new.qty is distinct from old.qty) then
      if coalesce(new.adj_note,'') = '' then raise exception 'Adjustments need original values and a note'; end if;
      -- the "original" is always what the engineer sent, never a typed value
      new.orig_pct := coalesce(old.orig_pct, old.pct);
      new.orig_qty := coalesce(old.orig_qty, old.qty);
    else
      new.orig_pct := old.orig_pct; new.orig_qty := old.orig_qty;
    end if;
    -- Planning's fields stay as they are
    new.reviewed_at := old.reviewed_at; new.reviewer_role := old.reviewer_role; new.review_comment := old.review_comment;
    new.cm_by := case when new.status = 'endorsed' then auth.uid() else old.cm_by end;
    new.reviewer_user := case when new.status = 'returned' then auth.uid() else old.reviewer_user end;
    new.log := pu_log_merge(old.log, new.log, array['endorsed','returned','adjusted']);
    return new;
  end if;

  if r = 'planner' then
    if need_cm then
      if not (old.status = 'endorsed' and new.status in ('approved','submitted')) then
        raise exception 'Planning can approve, or return to the Construction Manager, updates approved by the CM'; end if;
    else
      if not (old.status in ('submitted','endorsed') and new.status in ('approved','returned')) then
        raise exception 'Planning can only approve or return submitted updates'; end if;
    end if;
    if new.pct is distinct from old.pct or new.qty is distinct from old.qty then
      raise exception 'Planning cannot change values — return instead'; end if;
    -- the CM's fields stay as they are
    new.cm_comment := old.cm_comment; new.orig_pct := old.orig_pct; new.orig_qty := old.orig_qty;
    new.adj_at := old.adj_at; new.adj_note := old.adj_note; new.cm_at := old.cm_at; new.cm_by := old.cm_by;
    if need_cm and new.status = 'submitted' then
      if coalesce(new.review_comment,'') = '' then raise exception 'A note is required when returning to the Construction Manager'; end if;
      new.cm_at := null; new.cm_by := null; new.reviewer_role := 'PL';
    end if;
    new.reviewer_user := auth.uid();
    new.log := pu_log_merge(old.log, new.log, array['approved','returned','returned_cm']);
    return new;
  end if;

  raise exception 'Role % cannot change progress updates', r;
end $function$;

-- ── M2: only the admin deletes projects (deleting a project deletes its activities and updates) ──
do $$ begin
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='projects' and policyname='p_projects_delete_admin_only') then
    create policy p_projects_delete_admin_only on public.projects as restrictive for delete using (public.app_role() = 'admin');
  end if;
  -- same rule for activities (db/28 — added here too in case db/28 was not run on this database)
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='activities' and policyname='p_act_delete_admin_only') then
    create policy p_act_delete_admin_only on public.activities as restrictive for delete using (public.app_role() = 'admin');
  end if;
end $$;

-- ── M3: phone notifications only for users with access ───────────────────────────────────────
create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_ua text default null)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if not app_has_access() then raise exception 'No access yet — ask the administrator'; end if;
  insert into public.push_subscriptions (endpoint, user_id, p256dh, auth, ua)
  values (p_endpoint, auth.uid(), p_p256dh, p_auth, left(p_ua, 300))
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, ua = excluded.ua, created_at = now();
end $function$;
revoke all on function public.push_subscribe(text, text, text, text) from public, anon;
grant execute on function public.push_subscribe(text, text, text, text) to authenticated;

-- ── M5: daily limit for the assistant's voice (only where db/32 created the assistant log) ──────
do $$ begin
  if to_regclass('private.assistant_log') is not null then
    alter table private.assistant_log add column if not exists kind text not null default 'q';

    create or replace function public.assistant_take(p_limit int default 60)
    returns int language plpgsql security definer set search_path = public, private as $f$
    declare n int; d date := (now() at time zone 'Africa/Cairo')::date;
    begin
      if auth.uid() is null or not app_has_access() then return -2; end if;
      select count(*) into n from private.assistant_log
       where user_id = auth.uid() and kind = 'q' and (at at time zone 'Africa/Cairo')::date = d;
      if n >= greatest(1, least(p_limit, 500)) then return -1; end if;
      insert into private.assistant_log(user_id, kind) values (auth.uid(), 'q');
      return greatest(1, least(p_limit, 500)) - n - 1;
    end $f$;
    revoke all on function public.assistant_take(int) from public, anon;
    grant execute on function public.assistant_take(int) to authenticated;

    create or replace function public.assistant_take_tts(p_limit int default 150)
    returns int language plpgsql security definer set search_path = public, private as $f$
    declare n int; d date := (now() at time zone 'Africa/Cairo')::date;
    begin
      if auth.uid() is null or not app_has_access() then return -2; end if;
      select count(*) into n from private.assistant_log
       where user_id = auth.uid() and kind = 'tts' and (at at time zone 'Africa/Cairo')::date = d;
      if n >= greatest(1, least(p_limit, 1000)) then return -1; end if;
      insert into private.assistant_log(user_id, kind) values (auth.uid(), 'tts');
      return greatest(1, least(p_limit, 1000)) - n - 1;
    end $f$;
    revoke all on function public.assistant_take_tts(int) from public, anon;
    grant execute on function public.assistant_take_tts(int) to authenticated;
  end if;
end $$;
