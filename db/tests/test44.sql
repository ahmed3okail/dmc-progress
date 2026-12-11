-- run after db/44 (follows test43)
create table r44(n serial, k text, v text);
grant all on r44 to authenticated, anon; grant all on r44_n_seq to authenticated, anon;
delete from mails;
-- acme engineer (b2) asks for a project twice -> one open request, one mail per call
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
select user_help_request('no_project', null);
select user_help_request('no_project', 'please add me');
insert into r44(k,v) values ('my requests', (select jsonb_array_length(my_help_requests())::text));
do $$ begin perform user_help_request('other', '  '); insert into r44(k,v) values('empty note','ALLOWED-BAD'); exception when others then insert into r44(k,v) values('empty note','blocked: '||sqlerrm); end $$;
select user_help_request('other', 'cannot see photos');
do $$ begin perform admin_help_requests(); insert into r44(k,v) values('engineer reads admin list','ALLOWED-BAD'); exception when others then insert into r44(k,v) values('engineer reads admin list','blocked: '||sqlerrm); end $$;
do $$ begin perform * from help_requests; insert into r44(k,v) values('direct table','ALLOWED-BAD'); exception when others then insert into r44(k,v) values('direct table','blocked: '||sqlerrm); end $$;
reset role;
set role anon;
do $$ begin perform user_help_request('other','x'); insert into r44(k,v) values('anon','ALLOWED-BAD'); exception when others then insert into r44(k,v) values('anon','blocked: '||sqlerrm); end $$;
reset role;
-- acme admin sees them, marks one done
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
insert into r44(k,v) values ('admin sees', (select jsonb_array_length(admin_help_requests())::text));
insert into r44(k,v) values ('first kind', (select admin_help_requests()->0->>'kind'));
select admin_help_done((select (admin_help_requests()->0->>'id')::bigint));
insert into r44(k,v) values ('open after done', (select count(*)::text from jsonb_array_elements(admin_help_requests()) e where e->>'status'='open'));
reset role;
-- DME admin sees none of acme's
select as_user('00000000-0000-0000-0000-000000000001'); set role authenticated;
do $$ begin insert into r44(k,v) values ('other company sees', (select jsonb_array_length(admin_help_requests())::text)); exception when others then insert into r44(k,v) values('other company sees','blocked: '||sqlerrm); end $$;
do $$ begin perform admin_help_done(1); insert into r44(k,v) values('other company done','ALLOWED-BAD'); exception when others then insert into r44(k,v) values('other company done','blocked: '||sqlerrm); end $$;
reset role;
insert into r44(k,v) values ('mails', (select string_agg(body->>'kind'||' '||coalesce(body->>'what','')||' → '||coalesce(body->>'to','?'), ', ' order by n) from mails));
select k, v from r44 order by n;
