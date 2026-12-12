-- run after db/46 (follows test45)
create table r46(n serial, k text, v text);
grant all on r46 to authenticated, anon; grant all on r46_n_seq to authenticated, anon;
delete from mails;
-- engineer b2 asks twice within 30 min -> one new mail only; after 30 min -> mail again
update help_requests set status='done';
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
select user_help_request('no_project', null);
select user_help_request('no_project', null);
reset role;
insert into r46(k,v) values ('mails after 2 quick asks', (select count(*)::text from mails));
update help_requests set mailed_at = now() - interval '31 minutes' where status='open';
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
select user_help_request('no_project', 'again');
reset role;
insert into r46(k,v) values ('mails after ask 31 min later', (select count(*)::text from mails));
insert into r46(k,v) values ('push trigger exists', (select count(*)::text from pg_trigger where tgname='trg_push_help'));
-- company profile
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
do $$ begin perform company_profile(); insert into r46(k,v) values('engineer reads profile','ALLOWED-BAD'); exception when others then insert into r46(k,v) values('engineer reads profile','blocked: '||sqlerrm); end $$;
do $$ begin perform company_profile_save('X',null,null,null,null,null); insert into r46(k,v) values('engineer saves profile','ALLOWED-BAD'); exception when others then insert into r46(k,v) values('engineer saves profile','blocked: '||sqlerrm); end $$;
reset role;
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select company_profile_save('Acme Co', 'أكمي', 'boss@acme.com', '+20 100 123 4567', 'Cairo', '123-456');
insert into r46(k,v) values ('profile after save', (select (company_profile() - 'projects' - 'users' - 'members')::text));
do $$ begin perform company_profile_save('Acme Co',null,'bad mail',null,null,null); insert into r46(k,v) values('bad email','ALLOWED-BAD'); exception when others then insert into r46(k,v) values('bad email','blocked: '||sqlerrm); end $$;
do $$ begin perform company_profile_save('Acme Co',null,null,'12',null,null); insert into r46(k,v) values('bad phone','ALLOWED-BAD'); exception when others then insert into r46(k,v) values('bad phone','blocked: '||sqlerrm); end $$;
do $$ begin perform company_profile_save('  ',null,null,null,null,null); insert into r46(k,v) values('empty name','ALLOWED-BAD'); exception when others then insert into r46(k,v) values('empty name','blocked: '||sqlerrm); end $$;
-- permanent password for an engineer (b1 = owner of acme)
select admin_set_password('00000000-0000-0000-0000-0000000000b2', 'Perm@nent123', true);
reset role;
insert into r46(k,v) values ('keep=true temp_pw', (select raw_user_meta_data->>'temp_pw' from auth.users where id='00000000-0000-0000-0000-0000000000b2'));
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select admin_set_password('00000000-0000-0000-0000-0000000000b2', 'Tempor@ry123');
reset role;
insert into r46(k,v) values ('default temp_pw', (select raw_user_meta_data->>'temp_pw' from auth.users where id='00000000-0000-0000-0000-0000000000b2'));
select k, v from r46 order by n;
