insert into private.signup_allow(email) values ('admin@dmc.local'),('civil.eng@dmc.local'),('planner@dmc.local'),('cm@dmc.local');
insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data) values
 ('00000000-0000-0000-0000-0000000000a1','admin@dmc.local','{"full_name":"Admin"}','{}'),
 ('00000000-0000-0000-0000-0000000000a2','civil.eng@dmc.local','{"full_name":"Civil"}','{}'),
 ('00000000-0000-0000-0000-0000000000a3','planner@dmc.local','{"full_name":"Planner"}','{}'),
 ('00000000-0000-0000-0000-0000000000a4','cm@dmc.local','{"full_name":"CM"}','{}');
update profiles set role='admin', discipline='CIV' where id='00000000-0000-0000-0000-0000000000a1';
update profiles set role='site', discipline='CIV' where id='00000000-0000-0000-0000-0000000000a2';
update profiles set role='planner' where id='00000000-0000-0000-0000-0000000000a3';
update profiles set role='cm', discipline='CIV' where id='00000000-0000-0000-0000-0000000000a4';
insert into projects(id,code,name,region) values ('P_PX-1','PX-1','DME project','nc');
insert into activities(id,project_id,code,name,discipline,planned_start,planned_finish,weight,budget_qty,unit) values
 ('A_1','P_PX-1','A1','Act 1','CIV',current_date-10,current_date+10,5,1,'LS'),('A_2','P_PX-1','A2','Act 2','CIV',current_date-3,current_date+3,2,1,'LS');
insert into project_members values ('P_PX-1','00000000-0000-0000-0000-0000000000a2'),('P_PX-1','00000000-0000-0000-0000-0000000000a4');
insert into chat_messages(id,room,sender,body) values (gen_random_uuid(),'general','00000000-0000-0000-0000-0000000000a1','hello DME');
insert into notifications(id,to_discipline,from_role,type,activity_ids,note) values ('n1','CIV','PL','missing','{A_1}','x');
select 1;
