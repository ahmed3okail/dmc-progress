insert into r9(k,v) values ('platform admins after db/39', (select string_agg(u.email,',' order by u.email) from private.platform_admins a join auth.users u on u.id=a.user_id));
-- owner, password only (aal1)
select as_user2('00000000-0000-0000-0000-0000000000f1','aal1'); set role authenticated;
insert into r9(k,v) values ('owner aal1 my_company', (select my_company()->>'code')||' platform_admin='||(select my_company()->>'platform_admin')||' member='||(select my_company()->>'platform_member'));
do $$ begin perform platform_companies(); insert into r9(k,v) values('owner aal1 platform list','ALLOWED-BAD'); exception when others then insert into r9(k,v) values('owner aal1 platform list','blocked: '||sqlerrm); end $$;
insert into r9(k,v) values ('owner aal1 sees companies', (select string_agg(code,',') from companies));
reset role;
-- owner with the code (aal2)
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
insert into r9(k,v) values ('owner aal2 my_company', 'platform_admin='||(select my_company()->>'platform_admin'));
insert into r9(k,v) values ('owner aal2 platform list', (select string_agg(code,',' order by code) from platform_companies()));
reset role;
-- DME admin even with aal2: no platform any more
select as_user2('00000000-0000-0000-0000-0000000000a1','aal2'); set role authenticated;
insert into r9(k,v) values ('DME admin aal2 my_company', (select my_company()->>'code')||' platform_admin='||(select my_company()->>'platform_admin')||' member='||(select my_company()->>'platform_member'));
do $$ begin perform platform_companies(); insert into r9(k,v) values('DME admin platform list','ALLOWED-BAD'); exception when others then insert into r9(k,v) values('DME admin platform list','blocked: '||sqlerrm); end $$;
insert into r9(k,v) values ('DME admin sees companies', (select string_agg(code,',') from companies));
reset role;
-- a DME user put into platform_admins by mistake still gets nothing
insert into private.platform_admins(user_id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
select as_user2('00000000-0000-0000-0000-0000000000a3','aal2'); set role authenticated;
insert into r9(k,v) values ('DME planner listed by mistake', 'platform_admin='||(select my_company()->>'platform_admin'));
reset role;
select set_config('request.jwt.claims','{}',false);
select k, v from r9 order by n;
