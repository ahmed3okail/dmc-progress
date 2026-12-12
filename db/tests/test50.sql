-- run after db/50 (follows test49). Each line says what is expected.
create table r50(n serial, k text, v text);
grant all on r50 to authenticated, anon; grant all on r50_n_seq to authenticated, anon;
update subscriptions set status = 'active', ends_at = null; update companies set status = 'active';
update subscriptions set plan = (select code from plans where max_users is null limit 1);
-- a second DME project (test49's P_PX-2 landed in acme because of the claims left set)
insert into projects(id,code,name,region,company_id) values ('P_PX-3','PX-3','DME project 3','nc',(select id from companies where code='dmc')) on conflict do nothing;
insert into activities(id,project_id,code,name,discipline,planned_start,planned_finish,weight,budget_qty,unit,company_id)
  values ('A_50','P_PX-3','A50','Act 50','CIV',current_date-5,current_date+5,1,1,'LS',(select id from companies where code='dmc')) on conflict do nothing;
create or replace function as_sess(u text, s text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub',u,'role','authenticated','session_id',s)::text, false) $$;
grant execute on function as_sess(text, text) to authenticated;

-- 1. sessions end when a function changes the password
create table if not exists auth.sessions(id uuid primary key, user_id uuid);
delete from auth.sessions;
insert into auth.sessions values ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1'),
  ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a1'),
  ('10000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-0000000000a2'),
  ('10000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-0000000000a2');
update companies set owner_id = '00000000-0000-0000-0000-0000000000a1' where code = 'dmc';
select as_sess('00000000-0000-0000-0000-0000000000a1','10000000-0000-0000-0000-000000000001'); set role authenticated;
select admin_set_password('00000000-0000-0000-0000-0000000000a2', 'Temp-Pass-123', false);
reset role;
insert into r50(k,v) values ('1 engineer sessions after admin reset (expect 0)', (select count(*)::text from auth.sessions where user_id = '00000000-0000-0000-0000-0000000000a2'));
select as_sess('00000000-0000-0000-0000-0000000000a1','10000000-0000-0000-0000-000000000001'); set role authenticated;
select admin_set_password('00000000-0000-0000-0000-0000000000a1', 'Own-Pass-1234', true);
reset role;
insert into r50(k,v) values ('1 admin own change keeps only current session (expect 10000000-0000-0000-0000-000000000001)',
  (select string_agg(id::text, ',') from auth.sessions where user_id = '00000000-0000-0000-0000-0000000000a1'));
update auth.users set raw_user_meta_data = raw_user_meta_data where id = '00000000-0000-0000-0000-0000000000a1';
insert into r50(k,v) values ('1 other updates keep sessions (expect 1)', (select count(*)::text from auth.sessions where user_id = '00000000-0000-0000-0000-0000000000a1'));

-- 2. invite code
select as_user('00000000-0000-0000-0000-0000000000a1'); set role authenticated;
create temp table tok as select admin_allow_signup('new.eng@dmc.local') t;
reset role;
do $$ begin insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data) values ('00000000-0000-0000-0000-0000000000c1','new.eng@dmc.local','{"full_name":"Thief"}','{}');
  insert into r50(k,v) values('2 sign-up without code (expect blocked)','ALLOWED-BAD'); exception when others then insert into r50(k,v) values('2 sign-up without code (expect blocked)','blocked'); end $$;
do $$ begin insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data) values ('00000000-0000-0000-0000-0000000000c1','new.eng@dmc.local','{"full_name":"Thief","invite":"00"}','{}');
  insert into r50(k,v) values('2 sign-up wrong code (expect blocked)','ALLOWED-BAD'); exception when others then insert into r50(k,v) values('2 sign-up wrong code (expect blocked)','blocked'); end $$;
insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data)
  values ('00000000-0000-0000-0000-0000000000a5','new.eng@dmc.local', jsonb_build_object('full_name','New eng','invite',(select t from tok)),'{}');
insert into r50(k,v) values ('2 sign-up with code (expect dmc / no invite key)',
  (select (select code from companies where id = p.company_id) || ' / ' || coalesce(u.raw_user_meta_data->>'invite','no invite key')
     from profiles p join auth.users u on u.id = p.id where p.id = '00000000-0000-0000-0000-0000000000a5'));
insert into r50(k,v) values ('2 anon cannot call admin_allow_signup (expect false)', has_function_privilege('anon','public.admin_allow_signup(text)','execute')::text);

-- 6. engineer can't touch a colleague's update
update profiles set role = 'site', discipline = 'CIV' where id = '00000000-0000-0000-0000-0000000000a5';
insert into project_members(project_id, user_id) values ('P_PX-1','00000000-0000-0000-0000-0000000000a5') on conflict do nothing;
delete from progress_updates where id in ('U50a');
select as_user('00000000-0000-0000-0000-0000000000a2'); set role authenticated;
insert into progress_updates(id,activity_id,discipline,pct,status) values ('U50a','A_2','CIV',20,'draft');
with x as (update progress_updates set pct = 25 where id = 'U50a' returning 1)
  insert into r50(k,v) values ('6 owner edits own draft (expect 1)', (select count(*)::text from x));
reset role;
select as_user('00000000-0000-0000-0000-0000000000a5'); set role authenticated;
do $$ begin update progress_updates set pct = 90, status = 'submitted' where id = 'U50a';
  insert into r50(k,v) values('6 colleague edits/submits draft (expect blocked)','ALLOWED-BAD'); exception when others then insert into r50(k,v) values('6 colleague edits/submits draft (expect blocked)','blocked'); end $$;
reset role;
select as_user('00000000-0000-0000-0000-0000000000a2'); set role authenticated;
with x as (update progress_updates set status = 'submitted' where id = 'U50a' returning 1)
  insert into r50(k,v) values ('6 owner submits (expect 1)', (select count(*)::text from x));
reset role;
select as_user('00000000-0000-0000-0000-0000000000a4'); set role authenticated;
with x as (update progress_updates set status = 'endorsed' where id = 'U50a' returning 1)
  insert into r50(k,v) values ('6 CM endorses (expect 1)', (select count(*)::text from x));
reset role;

-- 4. no repointing to another company's project
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
do $$ begin update activities set project_id = 'P_PX-1' where company_id = app_company() and id = (select id from activities where company_id = app_company() limit 1);
  insert into r50(k,v) values('4 acme moves activity into DME project (expect blocked)','ALLOWED-BAD'); exception when others then insert into r50(k,v) values('4 acme moves activity into DME project (expect blocked)','blocked'); end $$;
reset role;
select as_user('00000000-0000-0000-0000-0000000000a3'); set role authenticated;
with x as (update activities set project_id = 'P_PX-3' where id = 'A_2' returning 1)
  insert into r50(k,v) values ('4 DME planner moves activity inside DME (expect 1)', (select count(*)::text from x));
update activities set project_id = 'P_PX-1' where id = 'A_2';
reset role;

-- 5. notifications by project
insert into notifications(id,to_discipline,from_role,type,activity_ids,note,company_id) values ('n50','CIV','PL','missing','{A_50}','other project',(select id from companies where code='dmc')) on conflict do nothing;
select as_user('00000000-0000-0000-0000-0000000000a2'); set role authenticated;
insert into r50(k,v) values ('5 engineer sees own-project notif n1 / other-project n50 (expect 1 / 0)',
  (select count(*)::text from notifications where id = 'n1') || ' / ' || (select count(*)::text from notifications where id = 'n50'));
with x as (update notifications set done = true where id = 'n50' returning 1)
  insert into r50(k,v) values ('5 engineer ticks other-project notif (expect 0)', (select count(*)::text from x));
reset role;
select as_user('00000000-0000-0000-0000-0000000000a3'); set role authenticated;
insert into r50(k,v) values ('5 planner sees both (expect 2)', (select count(*)::text from notifications where id in ('n1','n50')));
reset role;

-- 7. push endpoint can't be taken over
delete from push_subscriptions where endpoint = 'https://push.example/e1';
select as_user('00000000-0000-0000-0000-0000000000a2'); set role authenticated;
select push_subscribe('https://push.example/e1','k1','a1','ua');
reset role;
select as_user('00000000-0000-0000-0000-0000000000a4'); set role authenticated;
select push_subscribe('https://push.example/e1','k2','a2','ua');
reset role;
insert into r50(k,v) values ('7 endpoint still belongs to first user (expect true / k1)',
  (select (user_id = '00000000-0000-0000-0000-0000000000a2')::text || ' / ' || p256dh from push_subscriptions where endpoint = 'https://push.example/e1'));

-- 8. settings need access
insert into private.signup_allow(email, expires_at, company_id) values ('bare@dmc.local', now()+interval '5 minutes', (select id from companies where code='dmc')) on conflict (email) do nothing;
insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data) select '00000000-0000-0000-0000-0000000000a6','bare@dmc.local','{}','{}'
  where not exists (select 1 from auth.users where id = '00000000-0000-0000-0000-0000000000a6');
update profiles set company_id = (select id from companies where code = 'dmc'), role = 'site', discipline = null where id = '00000000-0000-0000-0000-0000000000a6';
insert into app_settings(company_id, key, value) values ((select id from companies where code = 'dmc'), 'stale_days', '7') on conflict do nothing;
select as_user('00000000-0000-0000-0000-0000000000a6'); set role authenticated;
insert into r50(k,v) values ('8 no-access account reads settings (expect 0)', (select count(*)::text from app_settings));
reset role;
select as_user('00000000-0000-0000-0000-0000000000a2'); set role authenticated;
insert into r50(k,v) values ('8 engineer reads settings (expect >0)', (select (count(*) > 0)::text from app_settings));
reset role;

-- 10. grants
insert into r50(k,v) values ('10 authenticated TRUNCATE on activities (expect false)', has_table_privilege('authenticated','public.activities','truncate')::text);
insert into r50(k,v) values ('10 authenticated SELECT on activities (expect true)', has_table_privilege('authenticated','public.activities','select')::text);

select k, v from r50 order by n;
