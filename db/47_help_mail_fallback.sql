-- db/47 — team help requests: phone notification first, e-mail only as a fallback
-- (Ahmed 2026-12-12: "send the mail only when no notification reached the admin's app").
-- Run after db/46.
-- user_help_request no longer mails directly. The push Edge Function sends the phone
-- notification and, when it reached no device, calls help_mail_fallback(id) (service_role only).
-- help_requests.mailed_at keeps its meaning of "last time the admins were alerted" (30-min throttle).

alter table public.help_requests add column if not exists push_sent int;

create or replace function public.user_help_request(p_kind text, p_note text default null)
 returns bigint language plpgsql security definer set search_path = public
as $$
declare u uuid := auth.uid(); co uuid; k text := case when p_kind = 'no_project' then 'no_project' else 'other' end;
        n text := private.clean_text(p_note, 1000); v bigint; last timestamptz;
begin
  if u is null then raise exception 'Not signed in'; end if;
  select company_id into co from profiles where id = u;
  if co is null then raise exception 'No company'; end if;
  if k = 'other' and n is null then raise exception 'HELP_FIELDS'; end if;
  if (select count(*) from help_requests where user_id = u and created_at > now() - interval '1 day') >= 5 then raise exception 'HELP_BUSY'; end if;
  if (select count(*) from help_requests where company_id = co and created_at > now() - interval '1 hour') >= 30 then raise exception 'HELP_BUSY'; end if;
  if k = 'no_project' then
    select id, mailed_at into v, last from help_requests where user_id = u and kind = 'no_project' and status = 'open' limit 1;
    if v is not null then
      if last is not null and last > now() - interval '30 minutes' then
        update help_requests set note = coalesce(n, note) where id = v;   -- too soon: no new alert
        return v;
      end if;
      update help_requests set note = coalesce(n, note), created_at = now(), mailed_at = now(), push_sent = null where id = v;  -- trigger -> push
      return v;
    end if;
  end if;
  insert into help_requests(company_id, user_id, kind, note, mailed_at) values (co, u, k, n, now()) returning id into v;  -- trigger -> push
  return v;
end $$;
revoke all on function public.user_help_request(text, text) from public, anon;
grant execute on function public.user_help_request(text, text) to authenticated;

-- Called by the push function after it tried the phones. p_sent = phones reached.
-- Mails the company contact only when p_sent = 0. Returns true when a mail was queued.
create or replace function public.help_mail_fallback(p_id bigint, p_sent int default 0)
 returns boolean language plpgsql security definer set search_path = public
as $$
declare h record; em text; nm text;
begin
  select * into h from help_requests where id = p_id;
  if h.id is null or h.status <> 'open' then return false; end if;
  update help_requests set push_sent = coalesce(p_sent, 0) where id = p_id;
  if coalesce(p_sent, 0) > 0 then return false; end if;
  em := private.co_mail_to(h.company_id);
  if em is null then return false; end if;
  select coalesce(nullif(full_name, ''), email) into nm from profiles where id = h.user_id;
  perform public.mail_send(jsonb_build_object('kind', 'user_help', 'to', em, 'what', h.kind, 'name', nm,
    'login', (select email::text from auth.users where id = h.user_id), 'note', coalesce(h.note, ''),
    'company', (select name from companies where id = h.company_id)));
  return true;
end $$;
revoke all on function public.help_mail_fallback(bigint, int) from public, anon, authenticated;
grant execute on function public.help_mail_fallback(bigint, int) to service_role;
