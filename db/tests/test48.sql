-- run after db/48 (follows test47). Each line says what is expected.
create table r48(n serial, k text, v text);
grant all on r48 to authenticated, anon; grant all on r48_n_seq to authenticated, anon;
update subscriptions set status = 'active', ends_at = null where company_id = (select id from companies where code = 'acme');
update companies set status = 'active' where code = 'acme';
-- a second (non-owner) admin in acme
insert into private.signup_allow(email, company_id) values ('second@acme.local', (select id from companies where code = 'acme'));
insert into auth.users(id,email,encrypted_password,raw_user_meta_data,raw_app_meta_data)
  values ('00000000-0000-0000-0000-0000000000b3','second@acme.local','H0','{"full_name":"Second admin"}','{}');
update profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000000b3';
update companies set contact_email = 'boss@acme.example' where code = 'acme';

-- 1. contact e-mail
select as_user('00000000-0000-0000-0000-0000000000b3'); set role authenticated;
do $$ begin perform company_profile_save('Acme Co', null, 'evil@attacker.example', null, null, null); insert into r48(k,v) values('1 second admin changes contact e-mail (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('1 second admin changes contact e-mail (expect blocked)','blocked: '||sqlerrm); end $$;
do $$ begin perform company_profile_save('Acme Co 2', null, null, null, 'Giza', null); insert into r48(k,v) values('1 second admin edits name/city only (expect ok)','ok'); exception when others then insert into r48(k,v) values('1 second admin edits name/city only (expect ok)','BAD: '||sqlerrm); end $$;
reset role;
insert into r48(k,v) values ('1 contact after second admin (expect boss@acme.example)', (select contact_email from companies where code='acme'));
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
do $$ begin perform company_profile_save('Acme Co', null, 'new.boss@acme.example', null, null, null); insert into r48(k,v) values('1 owner changes contact e-mail (expect ok)','ok'); exception when others then insert into r48(k,v) values('1 owner changes contact e-mail (expect ok)','BAD: '||sqlerrm); end $$;
reset role;
insert into r48(k,v) values ('1 contact after owner (expect new.boss@acme.example)', (select contact_email from companies where code='acme'));

-- 2. chat read markers
insert into chat_reads(user_id, room) values ('00000000-0000-0000-0000-0000000000a1', 'general'), ('00000000-0000-0000-0000-0000000000a1', 'proj:P_PX-1')
  on conflict do nothing;
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
insert into r48(k,v) values ('2 acme admin sees DME read markers (expect 0)', (select count(*)::text from chat_reads where user_id = '00000000-0000-0000-0000-0000000000a1'));
insert into r48(k,v) values ('2 acme admin: DME project room visible (expect false)', chat_room_visible('proj:P_PX-1')::text);
reset role;
select as_user('00000000-0000-0000-0000-0000000000a3'); set role authenticated;
insert into r48(k,v) values ('2 DME planner sees DME admin markers (expect 2)', (select count(*)::text from chat_reads where user_id = '00000000-0000-0000-0000-0000000000a1'));
reset role;

-- 3. logins only in the own company
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
do $$ begin perform admin_allow_signup('ghost@dmc.local'); insert into r48(k,v) values('3 acme admin allows x@dmc.local (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('3 acme admin allows x@dmc.local (expect blocked)','blocked: '||sqlerrm); end $$;
do $$ begin perform admin_allow_signup('owner@newco.local'); insert into r48(k,v) values('3 acme admin allows x@newco.local (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('3 acme admin allows x@newco.local (expect blocked)','blocked: '||sqlerrm); end $$;
do $$ begin perform admin_allow_signup('site.eng@acme.local'); insert into r48(k,v) values('3 acme admin allows x@acme.local (expect ok)','ok'); exception when others then insert into r48(k,v) values('3 acme admin allows x@acme.local (expect ok)','BAD: '||sqlerrm); end $$;
do $$ begin perform admin_allow_signup('Real.Person@Gmail.com'); insert into r48(k,v) values('3 acme admin allows real e-mail (expect ok)','ok'); exception when others then insert into r48(k,v) values('3 acme admin allows real e-mail (expect ok)','BAD: '||sqlerrm); end $$;
reset role;
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
do $$ begin perform platform_allow_admin((select id from companies where code='acme'), 'x@dmc.local'); insert into r48(k,v) values('3 platform first admin with other domain (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('3 platform first admin with other domain (expect blocked)','blocked: '||sqlerrm); end $$;
do $$ begin perform platform_allow_admin((select id from companies where code='acme'), 'chief@acme.local'); insert into r48(k,v) values('3 platform first admin own domain (expect ok)','ok'); exception when others then insert into r48(k,v) values('3 platform first admin own domain (expect ok)','BAD: '||sqlerrm); end $$;
reset role;

-- 4. trial requests per sender
delete from trial_requests; delete from mails;
set role anon;
select set_config('request.headers', '{"cf-connecting-ip":"203.0.113.7"}', false);
select request_trial('Spam '||g, 'Spammer', 'spam'||g||'@x.example', null) from generate_series(1,3) g;
do $$ begin perform request_trial('Spam 4', 'Spammer', 'spam4@x.example', null); insert into r48(k,v) values('4 4th request same IP (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('4 4th request same IP (expect blocked)','blocked: '||sqlerrm); end $$;
select set_config('request.headers', '{"cf-connecting-ip":"198.51.100.9"}', false);
do $$ begin perform request_trial('Real Co', 'Real Person', 'real@co.example', null); insert into r48(k,v) values('4 request from another IP (expect ok)','ok'); exception when others then insert into r48(k,v) values('4 request from another IP (expect ok)','BAD: '||sqlerrm); end $$;
select set_config('request.headers', '', false);
reset role;
insert into r48(k,v) values ('4 stored requests (expect 4)', (select count(*)::text from trial_requests));
insert into r48(k,v) values ('4 IP never stored in clear (expect 0)', (select count(*)::text from trial_requests where src like '%203.0.113%'));
insert into r48(k,v) values ('4 new_trial mails (expect 4)', (select count(*)::text from mails where body->>'kind' = 'new_trial'));

-- 5. temporary password
insert into private.signup_allow(email, company_id) values ('temp.user@acme.local', (select id from companies where code = 'acme'));
insert into auth.users(id,email,encrypted_password,raw_user_meta_data,raw_app_meta_data)
  values ('00000000-0000-0000-0000-0000000000b4','temp.user@acme.local','TEMPHASH','{"full_name":"Temp","temp_pw":true}','{}');
insert into r48(k,v) values ('5 new temp account recorded (expect 1)', (select count(*)::text from private.temp_pw where user_id = '00000000-0000-0000-0000-0000000000b4'));
-- the user clears the flag without changing the password (auth.updateUser({data:{temp_pw:false}}))
update auth.users set raw_user_meta_data = raw_user_meta_data || '{"temp_pw":false}' where id = '00000000-0000-0000-0000-0000000000b4';
insert into r48(k,v) values ('5 flag after clearing without new password (expect true)', (select raw_user_meta_data->>'temp_pw' from auth.users where id = '00000000-0000-0000-0000-0000000000b4'));
-- password + flag in one statement (app: updateUser({password, data:{temp_pw:false}}))
update auth.users set encrypted_password = 'NEWHASH', raw_user_meta_data = raw_user_meta_data || '{"temp_pw":false}' where id = '00000000-0000-0000-0000-0000000000b4';
insert into r48(k,v) values ('5 flag after new password (expect false)', (select raw_user_meta_data->>'temp_pw' from auth.users where id = '00000000-0000-0000-0000-0000000000b4'));
insert into r48(k,v) values ('5 record removed (expect 0)', (select count(*)::text from private.temp_pw where user_id = '00000000-0000-0000-0000-0000000000b4'));
-- owner sets a temporary password, user changes only the password (flag clears by itself)
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select admin_set_password('00000000-0000-0000-0000-0000000000b4', 'Tempor@ry123');
reset role;
insert into r48(k,v) values ('5 after owner sets temp (expect true / 1)', (select (raw_user_meta_data->>'temp_pw')||' / '||(select count(*) from private.temp_pw where user_id = u.id) from auth.users u where id = '00000000-0000-0000-0000-0000000000b4'));
update auth.users set raw_user_meta_data = raw_user_meta_data - 'temp_pw' where id = '00000000-0000-0000-0000-0000000000b4';
insert into r48(k,v) values ('5 flag removed by user (expect true)', (select raw_user_meta_data->>'temp_pw' from auth.users where id = '00000000-0000-0000-0000-0000000000b4'));
update auth.users set encrypted_password = 'OTHERHASH' where id = '00000000-0000-0000-0000-0000000000b4';
insert into r48(k,v) values ('5 flag after password-only change (expect false)', (select raw_user_meta_data->>'temp_pw' from auth.users where id = '00000000-0000-0000-0000-0000000000b4'));
update auth.users set updated_at = now() where id = '00000000-0000-0000-0000-0000000000b4';
insert into r48(k,v) values ('5 sign-in after that (expect false)', (select raw_user_meta_data->>'temp_pw' from auth.users where id = '00000000-0000-0000-0000-0000000000b4'));
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select admin_set_password('00000000-0000-0000-0000-0000000000b4', 'Perm@nent123', true);
reset role;
insert into r48(k,v) values ('5 permanent password (expect false / 0)', (select (raw_user_meta_data->>'temp_pw')||' / '||(select count(*) from private.temp_pw where user_id = u.id) from auth.users u where id = '00000000-0000-0000-0000-0000000000b4'));
-- reset link clears it as before
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
select platform_resend_login('00000000-0000-0000-0000-0000000000b4', 'Resent@12345');
reset role;
insert into r48(k,v) values ('5 platform resend (expect true / 1)', (select (raw_user_meta_data->>'temp_pw')||' / '||(select count(*) from private.temp_pw where user_id = u.id) from auth.users u where id = '00000000-0000-0000-0000-0000000000b4'));

-- 6. expired company: users read-only
update subscriptions set ends_at = current_date - 30, grace_days = 0 where company_id = (select id from companies where code = 'acme');
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
with x as (update profiles set job_title = 'changed' where id = '00000000-0000-0000-0000-0000000000b2' returning 1)
  insert into r48(k,v) values ('6 expired: admin edits a user (expect 0 rows)', (select count(*)::text from x));
with x as (update profiles set job_title = 'me' where id = '00000000-0000-0000-0000-0000000000b1' returning 1)
  insert into r48(k,v) values ('6 expired: own row (expect 1 row)', (select count(*)::text from x));
do $$ begin perform admin_allow_signup('late@acme.local'); insert into r48(k,v) values('6 expired: create account (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('6 expired: create account (expect blocked)','blocked: '||sqlerrm); end $$;
reset role;
update subscriptions set ends_at = null where company_id = (select id from companies where code = 'acme');
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
with x as (update profiles set job_title = 'changed' where id = '00000000-0000-0000-0000-0000000000b2' returning 1)
  insert into r48(k,v) values ('6 active again: admin edits a user (expect 1 row)', (select count(*)::text from x));
reset role;

-- 7. company row columns
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
do $$ begin perform (select contact_email from companies limit 1); insert into r48(k,v) values('7 engineer reads contact e-mail (expect blocked)','ALLOWED-BAD'); exception when others then insert into r48(k,v) values('7 engineer reads contact e-mail (expect blocked)','blocked: '||sqlerrm); end $$;
insert into r48(k,v) values ('7 engineer reads company name (expect Acme Co)', (select name from companies));
insert into r48(k,v) values ('7 my_company still works (expect acme)', (select my_company()->>'code'));
reset role;

-- views
insert into r48(k,v) values ('views security_invoker (expect 2)', (select count(*)::text from pg_class where relname in ('v_activity_progress','v_project_progress') and reloptions::text like '%security_invoker=true%'));
select k, v from r48 order by n;
