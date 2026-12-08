create table r9(n serial, k text, v text);
grant all on r9 to authenticated; grant all on r9_n_seq to authenticated;
create or replace function as_user2(u text, aal text) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub',u,'role','authenticated','aal',aal)::text, false) $$;
grant execute on function as_user2(text,text) to authenticated;
-- platform company + owner account (as the platform tab does)
insert into companies(id,code,name) values ('00000000-0000-0000-0000-00000000c0de','injaz','Injaz');
insert into subscriptions(company_id,plan,status) values ('00000000-0000-0000-0000-00000000c0de','enterprise','active');
insert into private.signup_allow(email,company_id,role) values ('owner@injaz.local','00000000-0000-0000-0000-00000000c0de','admin');
insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data) values ('00000000-0000-0000-0000-0000000000f1','owner@injaz.local','{"full_name":"Owner"}','{}');
insert into private.platform_admins(user_id) values ('00000000-0000-0000-0000-0000000000f1') on conflict do nothing;
insert into r9(k,v) values ('platform admins before db/39 re-run', (select string_agg(u.email,',' order by u.email) from private.platform_admins a join auth.users u on u.id=a.user_id));
