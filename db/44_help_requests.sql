-- 44: "tell my administrator" requests (2026-12-12, Ahmed: an account with no project opens an empty page
-- and can notify the company admin; floating support button for everyone).
-- Run after db/43. Any signed-in user of a company sends a short note to the company administrator;
-- the admin sees open requests in the Users tab and gets an e-mail (company contact e-mail).

create table if not exists public.help_requests (
  id bigserial primary key,
  company_id uuid not null references public.companies(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  kind text not null default 'other' check (kind in ('no_project','other')),
  note text check (length(note) <= 1000),
  status text not null default 'open' check (status in ('open','done')),
  created_at timestamptz not null default now(),
  done_at timestamptz,
  done_by uuid
);
create index if not exists help_requests_co on public.help_requests(company_id, status, created_at desc);
alter table public.help_requests enable row level security;
revoke all on public.help_requests from public, anon, authenticated;
revoke all on sequence public.help_requests_id_seq from public, anon, authenticated;

-- user side: one call, no admin rights needed
create or replace function public.user_help_request(p_kind text, p_note text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare u uuid := auth.uid(); co uuid; k text := case when p_kind = 'no_project' then 'no_project' else 'other' end;
        n text := private.clean_text(p_note, 1000); v bigint; nm text; em text;
begin
  if u is null then raise exception 'Not signed in'; end if;
  select company_id, coalesce(nullif(full_name, ''), email) into co, nm from profiles where id = u;
  if co is null then raise exception 'No company'; end if;
  if k = 'other' and n is null then raise exception 'HELP_FIELDS'; end if;
  if (select count(*) from help_requests where user_id = u and created_at > now() - interval '1 day') >= 5 then raise exception 'HELP_BUSY'; end if;
  if (select count(*) from help_requests where company_id = co and created_at > now() - interval '1 hour') >= 30 then raise exception 'HELP_BUSY'; end if;
  -- the same open "no project" request is not repeated: refresh it instead
  if k = 'no_project' then
    select id into v from help_requests where user_id = u and kind = 'no_project' and status = 'open' limit 1;
    if v is not null then update help_requests set note = coalesce(n, note), created_at = now() where id = v; return v; end if;
  end if;
  insert into help_requests(company_id, user_id, kind, note) values (co, u, k, n) returning id into v;
  em := private.co_mail_to(co);
  if em is not null then
    perform public.mail_send(jsonb_build_object('kind', 'user_help', 'to', em, 'what', k, 'name', nm,
      'login', (select email::text from auth.users where id = u), 'note', coalesce(n, ''),
      'company', (select name from companies where id = co)));
  end if;
  return v;
end $$;

-- my own open requests (so the empty page can say "already sent")
create or replace function public.my_help_requests()
 returns jsonb language sql stable security definer set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'status', status, 'created_at', created_at) order by id desc), '[]')
    from (select * from help_requests where user_id = auth.uid() order by id desc limit 10) x
$$;

-- admin side
create or replace function public.admin_help_requests()
 returns jsonb language sql stable security definer set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', h.id, 'kind', h.kind, 'note', h.note, 'status', h.status, 'created_at', h.created_at,
           'user_id', h.user_id, 'name', p.full_name, 'email', p.email, 'role', p.role, 'discipline', p.discipline,
           'projects', (select count(*) from project_members m where m.user_id = h.user_id)) order by h.status, h.id desc), '[]')
    from (select * from help_requests where company_id = private.co_admin_check()
            and (status = 'open' or done_at > now() - interval '7 days') order by id desc limit 100) h
    left join profiles p on p.id = h.user_id
$$;

create or replace function public.admin_help_done(p_id bigint)
 returns void language plpgsql security definer set search_path = public
as $$
declare co uuid := private.co_admin_check();
begin
  update help_requests set status = 'done', done_at = now(), done_by = auth.uid() where id = p_id and company_id = co;
  if not found then raise exception 'Not found'; end if;
end $$;

revoke all on function public.user_help_request(text, text), public.my_help_requests(), public.admin_help_requests(), public.admin_help_done(bigint) from public, anon;
grant execute on function public.user_help_request(text, text), public.my_help_requests(), public.admin_help_requests(), public.admin_help_done(bigint) to authenticated;
