-- run after test41 / test41_edge (acme owner boss@acme.local, contact Boss@Acme.example; platform owner ...f1)
create table r42(n serial, k text, v text);
grant all on r42 to authenticated, anon; grant all on r42_n_seq to authenticated, anon;
-- capture mails instead of sending
create table mails(n serial, body jsonb); grant all on mails to anon, authenticated; grant all on mails_n_seq to anon, authenticated;
create or replace function public.mail_send(p jsonb) returns void language sql security definer as $$ insert into mails(body) values (p) $$;
insert into r42(k,v) values ('login_email', private.login_email('Ahmed')||' '||private.login_email('boss@ACME')||' '||private.login_email('x@gmail.com'));
-- platform reset of acme admin
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
insert into r42(k,v) values ('platform reset acme', (select (platform_reset_admin((select id from companies where code='acme'),'NewTemp12345')) - 'name')::text);
do $$ begin perform platform_reset_admin((select id from companies where code='acme'),'short'); insert into r42(k,v) values('platform short pw','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('platform short pw','blocked: '||sqlerrm); end $$;
reset role;
insert into r42(k,v) values ('acme admin temp flag + pw', (select (raw_user_meta_data->>'temp_pw')||' '||(encrypted_password = extensions.crypt('NewTemp12345', encrypted_password)) from auth.users where email='boss@acme.local'));
-- platform without 2FA / company admin cannot
select as_user2('00000000-0000-0000-0000-0000000000f1','aal1'); set role authenticated;
do $$ begin perform platform_reset_admin((select id from companies where code='acme'),'NewTemp12345'); insert into r42(k,v) values('platform aal1 reset','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('platform aal1 reset','blocked: '||sqlerrm); end $$;
reset role;
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
do $$ begin perform platform_reset_admin((select id from companies where code='acme'),'NewTemp12345'); insert into r42(k,v) values('acme admin platform reset','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('acme admin platform reset','blocked: '||sqlerrm); end $$;
-- owner resets own engineer -> temp; own password -> not temp
select admin_set_password('00000000-0000-0000-0000-0000000000b2','EngPass12345');
select admin_set_password('00000000-0000-0000-0000-0000000000b1','OwnPass12345');
reset role;
insert into r42(k,v) values ('engineer temp / owner temp', (select string_agg(email||'='||coalesce(raw_user_meta_data->>'temp_pw','-'),', ' order by email) from auth.users where id in ('00000000-0000-0000-0000-0000000000b1','00000000-0000-0000-0000-0000000000b2')));
-- forgot password as anon
set role anon;
select request_password_reset('boss@acme','ar');
select request_password_reset('nobody@acme','ar');
select request_password_reset('admin','ar');
insert into r42(k,v) values ('anon reads pw_resets', (select 'n/a'));
do $$ begin perform * from private.pw_resets; insert into r42(k,v) values('anon reads tokens','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('anon reads tokens','blocked: '||sqlerrm); end $$;
reset role;
insert into r42(k,v) values ('mails after 3 requests', (select string_agg((body->>'kind')||'>'||(body->>'to')||' login='||(body->>'login'),', ') from mails));
select set_config('t.tok',(select body->>'token' from mails order by n desc limit 1),false);
-- 4 more for boss: only 2 more mails (3/hour)
set role anon;
select request_password_reset('boss@acme'); select request_password_reset('boss@acme'); select request_password_reset('boss@acme');
reset role;
insert into r42(k,v) values ('mails after limit', (select count(*)::text from mails));
set role anon;
do $$ begin perform reset_password_token('deadbeef','Whatever12345'); insert into r42(k,v) values('bad token','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('bad token','blocked: '||sqlerrm); end $$;
do $$ begin perform reset_password_token(current_setting('t.tok'),'short'); insert into r42(k,v) values('short pw via link','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('short pw via link','blocked: '||sqlerrm); end $$;
reset role;
select set_config('t.tok2',(select body->>'token' from mails order by n desc limit 1),false);
set role anon;
insert into r42(k,v) values ('reset with latest link', reset_password_token(current_setting('t.tok2'),'MyNewPass2026'));
do $$ begin perform reset_password_token(current_setting('t.tok2'),'Again1234567'); insert into r42(k,v) values('reuse link','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('reuse link','blocked: '||sqlerrm); end $$;
do $$ begin perform reset_password_token(current_setting('t.tok'),'Again1234567'); insert into r42(k,v) values('older link after reset','ALLOWED-BAD'); exception when others then insert into r42(k,v) values('older link after reset','blocked: '||sqlerrm); end $$;
reset role;
insert into r42(k,v) values ('boss pw + temp flag', (select (encrypted_password = extensions.crypt('MyNewPass2026', encrypted_password))||' temp='||(raw_user_meta_data->>'temp_pw') from auth.users where email='boss@acme.local'));
select set_config('request.jwt.claims','{}',false);
select k, v from r42 order by n;
