create table r41(n serial, k text, v text);
grant all on r41 to authenticated, anon; grant all on r41_n_seq to authenticated, anon;
insert into r41(k,v) values ('plans', (select string_agg(code||':'||coalesce(max_users::text,'∞')||'/'||coalesce(max_projects::text,'∞')||'/'||coalesce(max_activities::text,'∞')||':'||price_month||':'||active||':'||features::text,'  ' order by sort) from plans));
insert into r41(k,v) values ('subs', (select string_agg(c.code||'='||s.plan||'/'||s.status,', ' order by c.code) from subscriptions s join companies c on c.id=s.company_id));
-- anon reads plans, sends a trial request
set role anon;
insert into r41(k,v) values ('anon plans', (select count(*)::text from plans));
insert into r41(k,v) values ('anon trial request', request_trial('Nile Builders','Mona','mona@nile.example','01000000000')::text);
insert into r41(k,v) values ('anon same contact again (no dup)', request_trial('Nile Builders','Mona','MONA@nile.example')::text);
do $$ begin perform request_trial('Nile','Mona','not-an-email'); insert into r41(k,v) values('anon bad fields','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('anon bad fields','blocked: '||sqlerrm); end $$;
do $$ begin perform * from trial_requests; insert into r41(k,v) values('anon reads requests','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('anon reads requests','blocked: '||sqlerrm); end $$;
reset role;
insert into r41(k,v) values ('trial rows', (select count(*)::text from trial_requests));
-- acme admin (basic): features off
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
insert into r41(k,v) values ('acme my_company', (select my_company()->>'plan')||' '||(select my_company()->>'sub_status')||' price='||(select my_company()->>'price_month')||' feat='||(select (my_company()->'features')::text));
do $$ begin insert into weekly_reports(id,project_id,report_no,period,mode,sent_to,html) values ('WR_acme','P_acme_PX-1','W1','p','int',array['pm'],'x'); insert into r41(k,v) values('acme weekly report (basic)','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('acme weekly report (basic)','blocked: '||sqlerrm); end $$;
do $$ begin insert into inspection_requests(id,activity_id,project_id,ir_no) values ('IR_acme','A_acme_1','P_acme_PX-1','IR-1'); insert into r41(k,v) values('acme IR (basic)','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('acme IR (basic)','blocked: '||sqlerrm); end $$;
insert into r41(k,v) values ('acme pay request pro/year', company_payment_request('pro','year','TRX-77',(select id::text from companies where code='acme')||'/r1.jpg','paid')::text);
insert into r41(k,v) values ('acme sees its request', (select string_agg(plan||'/'||period||'/'||amount||'/'||status,',') from payment_requests));
do $$ begin perform company_payment_request('pro','month',null,'00000000-0000-0000-0000-000000000000/x.jpg'); insert into r41(k,v) values('acme receipt other folder','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('acme receipt other folder','blocked: '||sqlerrm); end $$;
do $$ begin insert into payment_requests(company_id,plan,period,amount) values ((select id from companies where code='acme'),'pro','year',1); insert into r41(k,v) values('acme direct insert cheap price','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('acme direct insert cheap price','blocked: '||sqlerrm); end $$;
do $$ begin perform platform_payment_requests(); insert into r41(k,v) values('acme platform list','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('acme platform list','blocked: '||sqlerrm); end $$;
reset role;
-- acme engineer cannot ask to pay
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
do $$ begin perform company_payment_request('pro','month'); insert into r41(k,v) values('acme engineer pay request','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('acme engineer pay request','blocked: '||sqlerrm); end $$;
insert into r41(k,v) values ('acme engineer sees requests', (select count(*)::text from payment_requests));
reset role;
-- DME admin (enterprise) cannot see acme's request
select as_user('00000000-0000-0000-0000-0000000000a1'); set role authenticated;
insert into r41(k,v) values ('DME admin sees acme requests', (select count(*)::text from payment_requests));
insert into r41(k,v) values ('DME feature report/qc/assistant', company_feature('report')||'/'||company_feature('qc')||'/'||company_feature('assistant'));
reset role;
-- platform owner approves
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
insert into r41(k,v) values ('platform trial list', (select string_agg(company_name||'/'||status,',') from platform_trial_requests()));
select platform_trial_decide((select min(id) from platform_trial_requests()),'done',null);
insert into r41(k,v) values ('platform pending payments', (select string_agg(company_code||':'||plan||'/'||period||'/'||amount||'/'||status,',') from platform_payment_requests()));
select platform_payment_decide((select min(id) from platform_payment_requests()), true, 'ok');
insert into r41(k,v) values ('acme after approve', (select plan||'/'||sub_status||'/ends='||(ends_at=(current_date + interval '1 year')::date)::text from platform_companies() where code='acme'));
do $$ begin perform platform_payment_decide((select min(id) from platform_payment_requests()), true); insert into r41(k,v) values('approve twice','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('approve twice','blocked: '||sqlerrm); end $$;
do $$ begin perform platform_set_subscription((select id from companies where code='acme'),'pro','trial',current_date+14); insert into r41(k,v) values('trial on pro','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('trial on pro','blocked: '||sqlerrm); end $$;
select platform_save_company(null,'nile','Nile','نايل');
insert into r41(k,v) values ('new company starts', (select plan||'/'||sub_status||'/days='||(ends_at-current_date)::text from platform_companies() where code='nile'));
reset role;
-- acme now pro: features on
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
insert into r41(k,v) values ('acme feature report/qc/assistant', company_feature('report')||'/'||company_feature('qc')||'/'||company_feature('assistant'));
do $$ begin insert into inspection_requests(id,activity_id,project_id,ir_no) values ('IR_acme2','A_acme_1','P_acme_PX-1','IR-2'); insert into r41(k,v) values('acme IR (pro)','ok'); exception when others then insert into r41(k,v) values('acme IR (pro)','error: '||sqlerrm); end $$;
insert into r41(k,v) values ('acme request status', (select string_agg(status||'/'||coalesce(reply,''),',') from payment_requests));
reset role;
-- db/41 extras
reset role;
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2');
set role authenticated;
insert into r41(k,v) values ('trial dup flags', (select string_agg(company_name||' user='||dup_user||' req='||dup_req||' co='||dup_company,',') from platform_trial_requests()));
select platform_set_contact((select id from companies where code='acme'),'Boss@Acme.example');
reset role;
insert into r41(k,v) values ('acme contact', (select contact_email from companies where code='acme'));
insert into r41(k,v) values ('cron job', (select string_agg(jobname||' '||schedule,',') from cron.job where jobname like 'injaz%'));
update subscriptions set status='trial', ends_at=current_date+4 where company_id=(select id from companies where code='acme');
insert into r41(k,v) values ('trial reminders sent', send_trial_reminders()::text);
set role anon;
do $$ begin perform mail_hook_ok('x'); insert into r41(k,v) values('anon mail_hook_ok','ALLOWED-BAD'); exception when others then insert into r41(k,v) values('anon mail_hook_ok','blocked: '||sqlerrm); end $$;
reset role;
select set_config('t.sec',(select secret from private.mail_config),false);
set role service_role;
insert into r41(k,v) values ('service mail_hook_ok good/bad', mail_hook_ok(current_setting('t.sec'))||'/'||mail_hook_ok('nope'));
reset role;
select set_config('request.jwt.claims','{}',false);
select k, v from r41 order by n;
