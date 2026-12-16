set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; begin
  -- message from job 2 combined with application from job 1: must be refused
  r := public.submit_safety_report_v2(null,null,'d2000000-0000-4000-8000-000000000002',null,'b1000000-0000-4000-8000-000000000001','harassment','normal',false,'dry run unrelated context test',now(),null,null,false,gen_random_uuid());
  if r->>'code' is distinct from 'report_target_context_mismatch' then raise exception 'FAIL unrelated context accepted: %', r; end if;
  -- job 1 combined with message of job 2: must be refused
  r := public.submit_safety_report_v2(null,'a1000000-0000-4000-8000-000000000001','d2000000-0000-4000-8000-000000000002',null,null,'harassment','normal',false,'dry run unrelated context test',now(),null,null,false,gen_random_uuid());
  if r->>'code' is distinct from 'report_target_context_mismatch' then raise exception 'FAIL job/message mismatch accepted: %', r; end if;
  -- consistent context accepted, severity server-derived
  r := public.submit_safety_report_v2('55555555-5555-4555-8555-555555555555','a2000000-0000-4000-8000-000000000002','d2000000-0000-4000-8000-000000000002',null,'b2000000-0000-4000-8000-000000000002','stalking','low',false,'dry run consistent context test',now(),null,null,false,'e0000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL consistent report rejected: %', r; end if;
  -- idempotent replay with same client request id
  r := public.submit_safety_report_v2('55555555-5555-4555-8555-555555555555','a2000000-0000-4000-8000-000000000002','d2000000-0000-4000-8000-000000000002',null,'b2000000-0000-4000-8000-000000000002','stalking','low',false,'dry run consistent context test',now(),null,null,false,'e0000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL replay: %', r; end if;
  if (select count(*) from public.safety_reports where client_request_id='e0000000-0000-4000-8000-000000000001')<>1 then raise exception 'FAIL duplicate report rows'; end if;
  if (select severity from public.safety_reports where client_request_id='e0000000-0000-4000-8000-000000000001')<>'high' then raise exception 'FAIL severity not server-derived'; end if;
  if (select reported_category from public.safety_reports where client_request_id='e0000000-0000-4000-8000-000000000001')<>'stalking' then raise exception 'FAIL reported_category'; end if;
end $t$;
-- outsider cannot report a private message they are not part of
set local request.jwt.claims = '{"sub":"33333333-3333-4333-8333-333333333333","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.submit_safety_report_v2(null,null,'d2000000-0000-4000-8000-000000000002',null,null,'harassment','normal',false,'outsider message probe',now(),null,null,false,gen_random_uuid());
  if r->>'code' is distinct from 'report_target_not_authorized' then raise exception 'FAIL outsider: %', r; end if;
end $t$;
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; v uuid; begin
  select id into v from public.safety_reports where client_request_id='e0000000-0000-4000-8000-000000000001';
  r := public.admin_update_safety_report_v1(v,'triaged','high','non staff attempt');
  if r->>'code' is distinct from 'staff_required' then raise exception 'FAIL non-staff review: %', r; end if;
end $t$;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
do $t$ declare r jsonb; v uuid; begin
  select id into v from public.safety_reports where client_request_id='e0000000-0000-4000-8000-000000000001';
  r := public.admin_update_safety_report_v1(v,'investigating','high','staff triage dry run');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL staff review: %', r; end if;
end $t$;
reset role;
do $t$ begin
  if not exists (select 1 from public.admin_audit_log a join public.safety_reports s on s.id::text=a.target_id where s.client_request_id='e0000000-0000-4000-8000-000000000001' and a.action='safety_report_review_updated' and a.actor_id='11111111-1111-4111-8111-111111111111') then raise exception 'FAIL audit missing'; end if;
end $t$;
insert into public.safety_reports(id,reporter_id,reported_user_id,category,description,client_request_id) values ('f0000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444','11111111-1111-4111-8111-111111111111','harassment','report naming the staff member',gen_random_uuid());
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.admin_update_safety_report_v1('f0000000-0000-4000-8000-000000000001','dismissed','low','dismissing report about me');
  if r->>'code' is distinct from 'staff_conflict_of_interest' then raise exception 'FAIL conflict: %', r; end if;
end $t$;
reset role;
select 'REPORTS_TESTS_PASS' result;
