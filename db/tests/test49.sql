-- run after db/49 (follows test48). Each line says what is expected.
create table r49(n serial, k text, v text);
grant all on r49 to authenticated, anon; grant all on r49_n_seq to authenticated, anon;
update subscriptions set status = 'active', ends_at = null where company_id in (select id from companies where code in ('acme','dmc'));
update companies set status = 'active';

-- 1. signed-out visitor
set role anon;
do $$ begin perform count(*) from profiles; insert into r49(k,v) values('1 anon reads profiles (expect blocked)','ALLOWED-BAD'); exception when others then insert into r49(k,v) values('1 anon reads profiles (expect blocked)','blocked'); end $$;
do $$ begin perform count(*) from activities; insert into r49(k,v) values('1 anon reads activities (expect blocked)','ALLOWED-BAD'); exception when others then insert into r49(k,v) values('1 anon reads activities (expect blocked)','blocked'); end $$;
do $$ begin insert into progress_updates(id) values ('x'); insert into r49(k,v) values('1 anon inserts update (expect blocked)','ALLOWED-BAD'); exception when others then insert into r49(k,v) values('1 anon inserts update (expect blocked)','blocked'); end $$;
do $$ begin perform count(*) from plans; insert into r49(k,v) values('1 anon reads plans (expect ok)','ok'); exception when others then insert into r49(k,v) values('1 anon reads plans (expect ok)','BAD: '||sqlerrm); end $$;
reset role;

-- 2. progress_updates scoped to projects the user can see
insert into projects(id,code,name,region) values ('P_PX-2','PX-2','Other DME project','nc') on conflict do nothing;
insert into activities(id,project_id,code,name,discipline,planned_start,planned_finish,weight,budget_qty,unit)
  values ('A_9','P_PX-2','A9','Act 9','CIV',current_date-5,current_date+5,1,1,'LS') on conflict do nothing;
delete from progress_updates where id in ('U49a','U49b');
-- civil engineer is a member of P_PX-1 only
select as_user('00000000-0000-0000-0000-0000000000a2'); set role authenticated;
do $$ begin insert into progress_updates(id,activity_id,discipline,pct,status) values ('U49a','A_1','CIV',10,'submitted');
  insert into r49(k,v) values('2 site: own project update (expect ok)','ok'); exception when others then insert into r49(k,v) values('2 site: own project update (expect ok)','BAD: '||sqlerrm); end $$;
do $$ begin insert into progress_updates(id,activity_id,discipline,pct,status) values ('U49b','A_9','CIV',10,'submitted');
  insert into r49(k,v) values('2 site: other project (expect blocked)','ALLOWED-BAD'); exception when others then insert into r49(k,v) values('2 site: other project (expect blocked)','blocked'); end $$;
reset role;
-- CM (member of P_PX-1) endorses: workflow still works
select as_user('00000000-0000-0000-0000-0000000000a4'); set role authenticated;
with x as (update progress_updates set status = 'endorsed' where id = 'U49a' returning 1)
  insert into r49(k,v) values ('2 cm endorses (expect 1)', (select count(*)::text from x));
reset role;
select as_user('00000000-0000-0000-0000-0000000000a3'); set role authenticated;
with x as (update progress_updates set status = 'approved' where id = 'U49a' returning 1)
  insert into r49(k,v) values ('2 planner approves (expect 1)', (select count(*)::text from x));
reset role;
-- acme admin can't touch the DME row
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
with x as (update progress_updates set pct = 99 where id = 'U49a' returning 1)
  insert into r49(k,v) values ('2 other company admin edits (expect 0)', (select count(*)::text from x));
reset role;

-- 3. search_path fixed
insert into r49(k,v) select '3 search_path set on '||p.proname||' (expect true)', (p.proconfig is not null)::text
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname in ('att_ok','clean_text','login_email');
insert into r49(k,v) values ('3 login_email still works (expect ali@dmc.local)', private.login_email(' Ali '));

select k, v from r49 order by n;
