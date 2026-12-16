do $t$ begin
  if has_function_privilege('anon','public.service_get_password_attestation_secret()','execute') then raise exception 'FAIL anon'; end if;
  if has_function_privilege('authenticated','public.service_get_password_attestation_secret()','execute') then raise exception 'FAIL authenticated'; end if;
  if has_function_privilege('public','public.service_get_password_attestation_secret()','execute') then raise exception 'FAIL public'; end if;
  if not has_function_privilege('service_role','public.service_get_password_attestation_secret()','execute') then raise exception 'FAIL service_role'; end if;
end $t$;
set local role authenticated;
do $t$ begin
  begin perform public.service_get_password_attestation_secret(); raise exception 'FAIL authenticated call';
  exception when insufficient_privilege then null; end;
end $t$;
reset role;
select 'PASSWORD_SECRET_READER_TESTS_PASS' result;
