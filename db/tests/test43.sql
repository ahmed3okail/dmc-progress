-- run after db/43 (follows test42: mails table + capture mail_send exist)
alter table auth.users add column if not exists last_sign_in_at timestamptz; alter table auth.users add column if not exists created_at timestamptz default now(); update auth.users set last_sign_in_at = now() where email = 'boss@acme.local'; insert into login_log(user_id, at) select id, now() - interval '2 days' from auth.users where email = 'boss@acme.local';
create table r43(n serial, k text, v text);
grant all on r43 to authenticated, anon; grant all on r43_n_seq to authenticated, anon;
delete from mails;
-- company admin opens a ticket + change request + quote
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select set_config('t.tk', company_ticket_open('Cannot upload the schedule', E'It fails\nat 50%', 'urgent')::text, false);
do $$ begin perform company_ticket_open('x', 'body'); insert into r43(k,v) values('short subject','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('short subject','blocked: '||sqlerrm); end $$;
select set_config('t.ch', company_change_request('users', 'We need more engineers', '12')::text, false);
select company_change_request('quote', 'Group of 4 companies', '250');
do $$ begin perform company_change_request('hack', 'x'); insert into r43(k,v) values('bad kind','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('bad kind','blocked: '||sqlerrm); end $$;
insert into r43(k,v) values ('admin sees own tickets', (select jsonb_array_length(company_tickets())::text));
do $$ begin perform * from support_tickets; insert into r43(k,v) values('direct table read','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('direct table read','blocked: '||sqlerrm); end $$;
do $$ begin perform platform_dashboard(); insert into r43(k,v) values('company admin dashboard','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('company admin dashboard','blocked: '||sqlerrm); end $$;
reset role;
-- engineer cannot open tickets
select as_user('00000000-0000-0000-0000-0000000000b2'); set role authenticated;
do $$ begin perform company_ticket_open('Engineer ticket', 'hi'); insert into r43(k,v) values('engineer ticket','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('engineer ticket','blocked: '||sqlerrm); end $$;
reset role;
set role anon;
do $$ begin perform company_tickets(); insert into r43(k,v) values('anon tickets','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('anon tickets','blocked: '||sqlerrm); end $$;
reset role;
-- DME admin cannot see acme tickets
select as_user('00000000-0000-0000-0000-000000000001'); set role authenticated;
do $$ begin insert into r43(k,v) values ('other company sees', (select coalesce(jsonb_array_length(company_tickets()),-1)::text)); exception when others then insert into r43(k,v) values('other company sees','blocked: '||sqlerrm); end $$;
reset role;
insert into r43(k,v) values ('mails to platform', (select string_agg(body->>'kind'||' '||coalesce(body->>'no',''), ', ' order by n) from mails));
-- platform side
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
insert into r43(k,v) values ('platform tickets', (select jsonb_array_length(platform_tickets())::text||' urgent='||(platform_tickets()->0->>'priority')));
select platform_ticket_reply(current_setting('t.tk')::bigint, 'Try a smaller file please', null);
select platform_change_decide(current_setting('t.ch')::bigint, 'wait_pay', 'OK, +5,000 EGP/month', '+5,000 EGP');
insert into r43(k,v) values ('quotes (auto draft)', (select string_agg(company_name||' '||status||' users='||coalesce(users::text,'-'), ', ') from platform_quotes()));
select set_config('t.q', (select id::text from platform_quotes() limit 1), false);
select platform_save_quote(current_setting('t.q')::bigint, (select id from companies where code='acme'), null, 'boss@acme.example', 'enterprise', 250, 120000, 'year', 'sent', 'first offer');
select platform_save_quote(null, null, 'Delta Towers', '0100', 'pro', 60, 85000, 'year', 'draft', null);
do $$ begin perform platform_save_quote(null, null, '', null, null, null, null, 'year', 'draft', null); insert into r43(k,v) values('quote no name','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('quote no name','blocked: '||sqlerrm); end $$;
insert into r43(k,v) values ('dashboard kpi', (select (platform_dashboard()->'kpi')::text));
insert into r43(k,v) values ('never list', (select string_agg(x->>'email'||' '||coalesce(x->>'company',''), ', ') from jsonb_array_elements(platform_dashboard()->'never') x));
insert into r43(k,v) values ('usage rows', (select jsonb_array_length(platform_dashboard()->'usage')::text));
insert into r43(k,v) values ('resend login', (select (platform_resend_login('00000000-0000-0000-0000-0000000000b2','Temp-Pass-2026'))::text));
select platform_save_quote(current_setting('t.q')::bigint, (select id from companies where code='acme'), null, null, 'enterprise', 250, 120000, 'year', 'accepted', null);
reset role;
insert into r43(k,v) values ('quote accepted -> change done', (select string_agg(kind||'='||status, ', ' order by id) from change_requests));
insert into r43(k,v) values ('ticket after reply', (select status||' last='||last_from||' msgs='||(select count(*) from ticket_messages m where m.ticket_id=t.id) from support_tickets t where id=current_setting('t.tk')::bigint));
insert into r43(k,v) values ('mails to customer', (select string_agg(body->>'kind'||'>'||coalesce(body->>'to',''), ', ' order by n) from mails where body->>'kind' in ('ticket_reply','change_reply')));
insert into r43(k,v) values ('b2 temp flag', (select raw_user_meta_data->>'temp_pw' from auth.users where id='00000000-0000-0000-0000-0000000000b2'));
-- customer replies -> ticket back to "new"
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select company_ticket_reply(current_setting('t.tk')::bigint, 'Still failing');
insert into r43(k,v) values ('change seen by customer', (select string_agg(kind||' '||status||' '||coalesce(reply,''), ' | ') from company_change_requests()));
reset role;
insert into r43(k,v) values ('ticket after customer reply', (select status||' last='||last_from from support_tickets where id=current_setting('t.tk')::bigint));
-- platform without 2FA
select as_user2('00000000-0000-0000-0000-0000000000f1','aal1'); set role authenticated;
do $$ begin perform platform_dashboard(); insert into r43(k,v) values('platform aal1 dashboard','ALLOWED-BAD'); exception when others then insert into r43(k,v) values('platform aal1 dashboard','blocked: '||sqlerrm); end $$;
reset role;
select set_config('request.jwt.claims','{}',false);
select k, v from r43 order by n;
