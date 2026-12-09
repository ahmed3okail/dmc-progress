-- EDGE: bad input
create table re(n serial, k text, v text); grant all on re to anon, authenticated, service_role; grant all on re_n_seq to anon, authenticated, service_role;
set role anon;
do $$ begin perform request_trial(repeat('x',300),'Mona','long@x.example'); insert into re(k,v) values('long company name','accepted?'); exception when others then insert into re(k,v) values('long company name',sqlerrm); end $$;
do $$ begin perform request_trial('Co','M','m1@x.example'); insert into re(k,v) values('1-char name','accepted'); exception when others then insert into re(k,v) values('1-char name',sqlerrm); end $$;
do $$ begin perform request_trial('Co X','Ali','  Spaces@X.Example  ','abcde'); insert into re(k,v) values('spaces email + phone abcde','accepted'); exception when others then insert into re(k,v) values('spaces email + phone abcde',sqlerrm); end $$;
do $$ begin perform request_trial('<script>alert(1)</script>','Ali','xss@x.example'); insert into re(k,v) values('html in company','accepted (shown escaped)'); exception when others then insert into re(k,v) values('html in company',sqlerrm); end $$;
do $$ begin perform request_trial(E'Evil\r\nBcc: a@b.c','Ali','crlf@x.example'); insert into re(k,v) values('newline in company','accepted'); exception when others then insert into re(k,v) values('newline in company',sqlerrm); end $$;
do $$ begin perform request_trial('Co','Ali',repeat('a',170)||'@x.example'); insert into re(k,v) values('170-char email','accepted?'); exception when others then insert into re(k,v) values('170-char email',sqlerrm); end $$;
reset role;
insert into re(k,v) values('stored', (select string_agg(company_name||'|'||coalesce(email,'∅')||'|'||coalesce(contact,'∅'),' ; ' order by id) from trial_requests where id>1));
-- payment: company on pro with usage above basic asks to pay for basic
select as_user('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
insert into re(k,v) values('acme usage', (select (my_company()->>'users')||' users, '||(my_company()->>'projects')||' proj, '||(my_company()->>'activities')||' act; plan '||(my_company()->>'plan')));
do $$ begin perform company_payment_request('basic','month','T1'); insert into re(k,v) values('pay for plan below usage','accepted'); exception when others then insert into re(k,v) values('pay for plan below usage',sqlerrm); end $$;
do $$ begin perform company_payment_request('enterprise','month','T2'); insert into re(k,v) values('pay enterprise (price "from")','accepted amount='||(select amount from payment_requests order by id desc limit 1)); exception when others then insert into re(k,v) values('pay enterprise',sqlerrm); end $$;
do $$ begin perform company_payment_request('pro','week','T3'); insert into re(k,v) values('bad period','accepted'); exception when others then insert into re(k,v) values('bad period',sqlerrm); end $$;
do $$ begin perform company_payment_request('pro','month',repeat('r',500)); insert into re(k,v) values('500-char reference','accepted, stored len '||(select length(reference) from payment_requests order by id desc limit 1)); exception when others then insert into re(k,v) values('500-char reference',sqlerrm); end $$;
reset role;
-- platform side
select as_user2('00000000-0000-0000-0000-0000000000f1','aal2'); set role authenticated;
do $$ begin perform platform_set_contact((select id from companies where code='acme'),'not an email'); insert into re(k,v) values('set_contact bad email','accepted: '||(select contact_email from companies where code='acme')); exception when others then insert into re(k,v) values('set_contact bad email',sqlerrm); end $$;
do $$ begin perform platform_save_company(null,'Acme','Dup',null,'active'); insert into re(k,v) values('dup code (case)','accepted'); exception when others then insert into re(k,v) values('dup code (case)',sqlerrm); end $$;
do $$ begin perform platform_save_company(null,'a','Short',null,'active'); insert into re(k,v) values('1-char code','accepted'); exception when others then insert into re(k,v) values('1-char code',sqlerrm); end $$;
do $$ begin perform platform_save_company(null,'new co','Space',null,'active'); insert into re(k,v) values('code with space','accepted'); exception when others then insert into re(k,v) values('code with space',sqlerrm); end $$;
do $$ begin perform platform_save_company(null,'okco','',null,'active'); insert into re(k,v) values('empty company name','accepted'); exception when others then insert into re(k,v) values('empty company name',sqlerrm); end $$;
do $$ begin perform platform_trial_decide(999999,'done',null); insert into re(k,v) values('decide missing request','silently ok'); exception when others then insert into re(k,v) values('decide missing request',sqlerrm); end $$;
do $$ begin perform platform_payment_decide((select id from payment_requests where status='pending' order by id limit 1), true, null); insert into re(k,v) values('approve pay below usage','approved -> plan '||(select plan from subscriptions where company_id=(select id from companies where code='acme'))); exception when others then insert into re(k,v) values('approve pay',sqlerrm); end $$;
reset role;
select k, v from re order by n;
