-- run after db/51 (follows test50). Each line says what is expected.
create table r51(n serial, k text, v text);
grant all on r51 to authenticated, anon; grant all on r51_n_seq to authenticated, anon;
-- a throw-away company "zz" with a full set of data
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
select platform_save_company(null,'zz','ZZ Test',null,'active');
reset role; select set_config('request.jwt.claims','{}',false);
update subscriptions set plan = (select code from plans where max_users is null limit 1), status='active', ends_at=null;
insert into private.signup_allow(email, expires_at, company_id) values
 ('boss@zz.local', now()+interval '5 minutes', (select id from companies where code='zz')),
 ('eng@zz.local', now()+interval '5 minutes', (select id from companies where code='zz')) on conflict (email) do nothing;
insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data) values
 ('00000000-0000-0000-0000-0000000000d1','boss@zz.local','{"full_name":"ZZ boss"}','{}'),
 ('00000000-0000-0000-0000-0000000000d2','eng@zz.local','{"full_name":"ZZ eng"}','{}');
update profiles set company_id = (select id from companies where code='zz'), role='admin' where id='00000000-0000-0000-0000-0000000000d1';
update profiles set company_id = (select id from companies where code='zz'), role='site', discipline='CIV' where id='00000000-0000-0000-0000-0000000000d2';
update companies set owner_id='00000000-0000-0000-0000-0000000000d1' where code='zz';
select as_user2('00000000-0000-0000-0000-0000000000d1','aal1');  -- claims only (stays superuser) so the company trigger knows the company
insert into projects(id,code,name,region,company_id) values ('P_zz_1','Z1','ZZ project','nc',(select id from companies where code='zz'));
insert into activities(id,project_id,code,name,discipline,planned_start,planned_finish,weight,budget_qty,unit,company_id)
  values ('X_zz_1','P_zz_1','Z1A','ZZ act','CIV',current_date-5,current_date+5,1,1,'LS',(select id from companies where code='zz'));
insert into project_members(project_id,user_id) values ('P_zz_1','00000000-0000-0000-0000-0000000000d2');
insert into progress_updates(id,activity_id,discipline,by_user,pct,status,company_id)
  values ('U_zz_1','X_zz_1','CIV','00000000-0000-0000-0000-0000000000d2',40,'approved',(select id from companies where code='zz'));
insert into weekly_reports(id,project_id,report_no,period,mode,sent_to,html,created_by,company_id)
  values ('W_zz_1','P_zz_1','1','w1','int','{pm}','<p>x</p>','00000000-0000-0000-0000-0000000000d1',(select id from companies where code='zz'));
insert into chat_messages(room,sender,body,company_id) values ('general','00000000-0000-0000-0000-0000000000d2','hi zz',(select id from companies where code='zz'));
insert into trial_requests(company_name,contact_name,contact,status,company_id) values ('ZZ Test','Mr ZZ','zz@example.com','done',(select id from companies where code='zz'));
select set_config('request.jwt.claims','{}',false);
insert into r51(k,v) values ('0 zz before: users/projects/updates/settings (expect 2/1/1/>0)',
  (select count(*) from profiles where company_id=(select id from companies where code='zz'))||'/'||
  (select count(*) from projects where company_id=(select id from companies where code='zz'))||'/'||
  (select count(*) from progress_updates where company_id=(select id from companies where code='zz'))||'/'||
  ((select count(*) from app_settings where company_id=(select id from companies where code='zz'))>0));
create temp table dme_before as select (select count(*) from profiles where company_id=(select id from companies where code='dmc')) u,
  (select count(*) from progress_updates where company_id=(select id from companies where code='dmc')) pu;
grant all on dme_before to authenticated;

-- 1. owner without the second factor
select as_user2('00000000-0000-0000-0000-0000000000f1','aal1'); set role authenticated;
do $$ begin perform platform_delete_company((select id from companies where code='zz'),'zz'); insert into r51(k,v) values('1 platform aal1 (expect blocked)','ALLOWED-BAD'); exception when others then insert into r51(k,v) values('1 platform aal1 (expect blocked)','blocked: '||sqlerrm); end $$;
reset role;
-- 2. a company admin (DME) cannot
select as_user2('00000000-0000-0000-0000-0000000000a1','aal2'); set role authenticated;
do $$ begin perform platform_delete_company((select id from companies where code='zz'),'zz'); insert into r51(k,v) values('2 DME admin (expect blocked)','ALLOWED-BAD'); exception when others then insert into r51(k,v) values('2 DME admin (expect blocked)','blocked: '||sqlerrm); end $$;
reset role;
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
-- 3. wrong / empty confirmation
do $$ begin perform platform_delete_company((select id from companies where code='zz'),'z'); insert into r51(k,v) values('3 wrong code (expect CONFIRM_MISMATCH)','ALLOWED-BAD'); exception when others then insert into r51(k,v) values('3 wrong code (expect CONFIRM_MISMATCH)',sqlerrm); end $$;
do $$ begin perform platform_delete_company((select id from companies where code='zz'),null); insert into r51(k,v) values('3 no code (expect CONFIRM_MISMATCH)','ALLOWED-BAD'); exception when others then insert into r51(k,v) values('3 no code (expect CONFIRM_MISMATCH)',sqlerrm); end $$;
-- 4. never the platform company
do $$ begin perform platform_delete_company((select id from companies where code='injaz'),'injaz'); insert into r51(k,v) values('4 injaz (expect CANNOT_DELETE_PLATFORM)','ALLOWED-BAD'); exception when others then insert into r51(k,v) values('4 injaz (expect CANNOT_DELETE_PLATFORM)',sqlerrm); end $$;
-- 5. delete zz (code typed with spaces / capitals)
insert into r51(k,v) values ('5 delete zz (expect code zz, users 2, projects 1, updates 1)',
  (select (r->>'code')||', users '||(r->>'users')||', projects '||(r->>'projects')||', updates '||(r->>'updates') from (select platform_delete_company((select id from companies where code='zz'),' ZZ ') r) x));
reset role; select set_config('request.jwt.claims','{}',false);
insert into r51(k,v) values ('6 zz company / accounts / profiles / projects / updates / chat left (expect 0/0/0/0/0/0)',
  (select count(*) from companies where code='zz')||'/'||(select count(*) from auth.users where email like '%@zz.local')||'/'||
  (select count(*) from profiles where id in ('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000d2'))||'/'||
  (select count(*) from projects where id='P_zz_1')||'/'||(select count(*) from progress_updates where id='U_zz_1')||'/'||
  (select count(*) from chat_messages where body='hi zz'));
insert into r51(k,v) values ('7 trial request kept, unlinked (expect 1)', (select count(*) from trial_requests where company_name='ZZ Test' and company_id is null));
insert into r51(k,v) values ('8 DME untouched (expect true)', (select (select count(*) from profiles where company_id=(select id from companies where code='dmc'))=u
  and (select count(*) from progress_updates where company_id=(select id from companies where code='dmc'))=pu from dme_before)::text);
insert into r51(k,v) values ('9 audit row on the platform company (expect zz)', (select old_row->>'code' from audit_log where table_name='companies' and action='DELETE' order by id desc limit 1));
-- 10. deleting the same company again
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
do $$ begin perform platform_delete_company('00000000-0000-0000-0000-000000000000','x'); insert into r51(k,v) values('10 unknown company (expect Company not found)','ALLOWED-BAD'); exception when others then insert into r51(k,v) values('10 unknown company (expect Company not found)',sqlerrm); end $$;
reset role; select set_config('request.jwt.claims','{}',false);
select k, v from r51 order by n;
