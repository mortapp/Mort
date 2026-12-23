set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.get_verification_intake_status_v1();
  if (r->>'document_collection_enabled')::boolean then raise exception 'FAIL intake reported enabled %', r; end if;
  if private.can_collect_my_verification_evidence() then raise exception 'FAIL can_collect true while unapproved'; end if;
end $t$;
reset role;
set local role anon;
do $t$ begin
  begin perform public.get_verification_intake_status_v1(); raise exception 'FAIL anon status';
  exception when insufficient_privilege then null; end;
end $t$;
reset role;
-- with approval on, an eligible confirmed teen may collect; an unconfirmed adult may not
update public.mort_release_control set verification_intake_approved = true, real_document_collection = true, maintenance_mode=false where is_primary;
update auth.users set email_confirmed_at = null where id='33333333-3333-4333-8333-333333333333';
set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ begin
  if not private.can_collect_my_verification_evidence() then raise exception 'FAIL eligible teen denied when approved'; end if;
  if not (public.get_verification_intake_status_v1()->>'document_collection_enabled')::boolean then raise exception 'FAIL status not enabled'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"33333333-3333-4333-8333-333333333333","role":"authenticated"}';
do $t$ begin
  if private.can_collect_my_verification_evidence() then raise exception 'FAIL unconfirmed adult allowed'; end if;
end $t$;
reset role;
select 'INTAKE_TESTS_PASS' result;
