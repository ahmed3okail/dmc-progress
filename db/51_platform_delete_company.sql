-- 51: platform owner can delete a whole company from the Platform tab (Ahmed 2026-12-12: "عايز زرار للمسح").
-- Typed confirmation: p_confirm must equal the company's code. Never the platform company 'injaz', never the caller's own company.
-- Order: collect the company's accounts, delete the company row (projects, activities, updates, reports, members, settings,
-- subscriptions, payments, tickets ... cascade; trial_requests / quotations keep the row with company_id = null),
-- then delete the accounts from auth.users. Photos in storage are not touched (paths are per project, unreachable after).
create or replace function public.platform_delete_company(p_company uuid, p_confirm text)
 returns jsonb language plpgsql security definer set search_path = public, auth
as $$
declare v_co public.companies; v_users uuid[]; v_res jsonb; v_pf uuid;
begin
  if not public.is_platform_admin() then raise exception 'Platform admin only'; end if;
  select * into v_co from public.companies where id = p_company for update;
  if not found then raise exception 'Company not found'; end if;
  if v_co.code = 'injaz' then raise exception 'CANNOT_DELETE_PLATFORM'; end if;
  if p_company = (select company_id from public.profiles where id = auth.uid()) then raise exception 'CANNOT_DELETE_OWN'; end if;
  if p_confirm is null or lower(trim(p_confirm)) <> lower(v_co.code) then raise exception 'CONFIRM_MISMATCH'; end if;

  select coalesce(array_agg(id), '{}') into v_users from public.profiles where company_id = p_company;
  -- an owner account that never got a profile row
  if v_co.owner_id is not null and not (v_co.owner_id = any(v_users))
     and not exists (select 1 from public.profiles where id = v_co.owner_id) then
    v_users := v_users || v_co.owner_id;
  end if;
  v_res := jsonb_build_object('code', v_co.code, 'name', v_co.name,
    'users', cardinality(v_users),
    'projects', (select count(*) from public.projects where company_id = p_company),
    'activities', (select count(*) from public.activities where company_id = p_company),
    'updates', (select count(*) from public.progress_updates where company_id = p_company));

  -- The audit triggers on these tables write audit_log rows that carry the company id, which would block the
  -- company row's cascade. So: delete the audited tables first (children before parents), then the accounts
  -- (profiles go with them), then the company's audit trail, then the company (everything else cascades).
  delete from public.progress_updates where company_id = p_company;
  delete from public.project_members where company_id = p_company;
  delete from public.weekly_reports where company_id = p_company;
  delete from public.activities where company_id = p_company;
  delete from public.projects where company_id = p_company;
  delete from public.app_settings where company_id = p_company;
  delete from auth.users where id = any(v_users);
  delete from public.profiles where company_id = p_company;
  delete from public.audit_log where company_id = p_company;
  delete from public.companies where id = p_company;

  select id into v_pf from public.companies where code = 'injaz';
  insert into public.audit_log(table_name, row_id, action, old_row, new_row, company_id)
  values ('companies', p_company::text, 'DELETE', v_res, jsonb_build_object('by', auth.uid()), v_pf);
  return v_res;
end $$;
revoke all on function public.platform_delete_company(uuid, text) from public, anon;
grant execute on function public.platform_delete_company(uuid, text) to authenticated;
