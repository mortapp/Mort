insert into public.role_requests(id,user_id,requested_role,status) values ('22222222-2222-4222-8222-222222222222','11111111-1111-4111-8111-111111111111','teen','pending');
insert into public.verification_cases(id,user_id,verification_type,status,provider) values ('77777777-7777-4777-8777-777777777777','11111111-1111-4111-8111-111111111111','identity','pending','mort_staff_review');
insert into public.verification_cases(id,user_id,verification_type,status,provider) values ('88888888-8888-4888-8888-888888888888','33333333-3333-4333-8333-333333333333','identity','pending','mort_staff_review');
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
do $t$ declare r jsonb; begin
  if not private.has_staff_role(array['admin']::public.mort_role[]) then raise exception 'fixture: staff role not effective'; end if;
  begin perform public.mort_review_role_request('22222222-2222-4222-8222-222222222222', false, 'x');
    raise exception 'FAIL self role review allowed';
  exception when insufficient_privilege then null; end;
  begin perform public.mort_review_verification_case('77777777-7777-4777-8777-777777777777','rejected','x');
    raise exception 'FAIL self verification review allowed';
  exception when insufficient_privilege then null; end;
  r := public.mort_record_staff_document_review('77777777-7777-4777-8777-777777777777','rejected','x');
  if r->>'code' is distinct from 'staff_self_review_forbidden' then raise exception 'FAIL self document review: %', r; end if;
  -- reviewing someone else still works (rejection path, audit written)
  perform public.mort_review_verification_case('88888888-8888-4888-8888-888888888888','rejected','other user');
end $t$;
reset role;
do $t$ begin
  if not exists (select 1 from public.admin_audit_log where target_id='88888888-8888-4888-8888-888888888888' and action='verification_reviewed' and actor_id='11111111-1111-4111-8111-111111111111') then
    raise exception 'FAIL audit row missing for staff verification review'; end if;
  if (select status::text from public.verification_cases where id='88888888-8888-4888-8888-888888888888')<>'rejected' then raise exception 'FAIL status not updated'; end if;
end $t$;
-- account deletion alerts go to user_roles admins, not profiles.role
update public.profiles set role='adult' where id='11111111-1111-4111-8111-111111111111';
select private.mort_notify_staff_account_deletion(gen_random_uuid(),'requested');
do $t$ begin
  if not exists (select 1 from public.notifications where user_id='11111111-1111-4111-8111-111111111111' and notification_type='staff_account_deletion_review') then
    raise exception 'FAIL staff (user_roles admin) not notified'; end if;
end $t$;
select 'SELF_REVIEW_TESTS_PASS' result;
