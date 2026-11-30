-- 36: direct link to Primavera P6 (p6-connector/, runs on the company server).
-- Two small tables; no change to existing tables, triggers or policies.
--   p6_sync_runs : one row per project per run (pull / push), for the admin / Planning to see what happened
--   p6_push_log  : which approved update was already sent to P6, so it is never sent twice
-- The connector signs in as a normal Injaz account with the Planning role (e.g. p6.sync),
-- so all writes go through the existing RLS + workflow triggers.
-- NOT applied anywhere yet. Apply on the v2 test DB first.

create table if not exists public.p6_sync_runs (
  id bigint generated always as identity primary key,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  mode text not null check (mode in ('eppm','db')),
  direction text not null check (direction in ('pull','push')),
  project_code text,
  dry_run boolean not null default false,
  ok boolean not null default true,
  summary jsonb not null default '{}'::jsonb,
  error text,
  by_user uuid default auth.uid() references public.profiles(id)
);
create index if not exists p6_sync_runs_started on public.p6_sync_runs (started_at desc);
alter table public.p6_sync_runs enable row level security;

create table if not exists public.p6_push_log (
  update_id text primary key references public.progress_updates(id) on delete cascade,
  project_id text not null references public.projects(id) on delete cascade,
  activity_id text not null references public.activities(id) on delete cascade,
  pct integer,
  actual_start date,
  actual_finish date,
  target text not null check (target in ('eppm','db')),
  result text not null default 'pushed' check (result in ('pushed','same')),
  pushed_at timestamptz not null default now(),
  by_user uuid default auth.uid() references public.profiles(id)
);
create index if not exists p6_push_log_project on public.p6_push_log (project_id);
alter table public.p6_push_log enable row level security;

do $$ begin
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='p6_sync_runs' and policyname='p_p6run_read') then
    create policy p_p6run_read on public.p6_sync_runs for select to authenticated
      using (app_role() in ('admin'::app_role,'planner'::app_role,'pm'::app_role));
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='p6_sync_runs' and policyname='p_p6run_insert') then
    create policy p_p6run_insert on public.p6_sync_runs for insert to authenticated
      with check (app_role() in ('admin'::app_role,'planner'::app_role) and by_user = auth.uid());
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='p6_push_log' and policyname='p_p6push_read') then
    create policy p_p6push_read on public.p6_push_log for select to authenticated
      using (app_role() in ('admin'::app_role,'planner'::app_role,'pm'::app_role));
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='p6_push_log' and policyname='p_p6push_insert') then
    create policy p_p6push_insert on public.p6_push_log for insert to authenticated
      with check (app_role() in ('admin'::app_role,'planner'::app_role) and by_user = auth.uid());
  end if;
end $$;

revoke all on public.p6_sync_runs, public.p6_push_log from anon;
grant select, insert on public.p6_sync_runs, public.p6_push_log to authenticated;
