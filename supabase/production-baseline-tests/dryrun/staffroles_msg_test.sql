set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.mort_current_staff_roles_v1();
  if (r->>'is_admin')::boolean is not true or (r->>'is_moderator')::boolean then raise exception 'FAIL staff flags %', r; end if;
end $t$;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.mort_current_staff_roles_v1();
  if (r->>'is_admin')::boolean or (r->>'is_moderator')::boolean then raise exception 'FAIL teen got staff flags %', r; end if;
end $t$;
reset role;
-- blocked staff loses flags even with user_roles row
update public.profiles set blocked_until = now() + interval '1 day' where id='11111111-1111-4111-8111-111111111111';
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
do $t$ begin
  if (public.mort_current_staff_roles_v1()->>'is_admin')::boolean then raise exception 'FAIL blocked admin still admin'; end if;
end $t$;
reset role;
set local role anon;
do $t$ begin begin perform public.mort_current_staff_roles_v1(); raise exception 'FAIL anon'; exception when insufficient_privilege then null; end; end $t$;
reset role;
do $t$ begin
  if private.scan_message_body('send me n' || U&'\2066' || 'udes', false) <> 'blocked' then raise exception 'FAIL isolate bypass'; end if;
  if private.scan_message_body('pay me on ven' || U&'\00AD' || 'mo first', true) <> 'blocked' then raise exception 'FAIL soft hyphen payment bypass'; end if;
  if private.scan_message_body('Hi, I can mow the lawn Saturday at 10am.', true) <> 'clean' then raise exception 'FAIL benign message flagged'; end if;
end $t$;
select 'STAFFROLES_MSG_TESTS_PASS' result;
