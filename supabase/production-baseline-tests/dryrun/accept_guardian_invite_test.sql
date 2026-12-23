-- Fixtures: teen 4444 with pending link + invite; guardian 6666 (adult, confirmed).
reset role;
update public.profiles set date_of_birth = '1975-01-01' where id = '66666666-6666-4666-8666-666666666666';
insert into public.guardian_links(id, teen_user_id, status, initiated_by) values ('c7000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444','pending','44444444-4444-4444-8444-444444444444');
insert into private.guardian_invite_codes(guardian_link_id, teen_user_id, code_sha256, expires_at)
values ('c7000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444', encode(extensions.digest(convert_to(repeat('ab',32),'utf8'),'sha256'),'hex'), now()+interval '1 day');
set local role authenticated;
-- non-guardian (adult 5555) is rejected
set local request.jwt.claims = '{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}';
do $t$ begin
  begin perform public.accept_guardian_invite(repeat('ab',32)); raise exception 'FAIL non-guardian accepted';
  exception when insufficient_privilege then if sqlerrm <> 'adult_guardian_account_required' then raise; end if; end;
end $t$;
set local request.jwt.claims = '{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated"}';
do $t$ declare r jsonb; begin
  begin perform public.accept_guardian_invite(repeat('cd',32)); raise exception 'FAIL wrong code accepted';
  exception when invalid_parameter_value then null; end;
  r := public.accept_guardian_invite(upper(repeat('ab',32)));
  if (r->>'ok')::boolean is not true or r->>'link_id' <> 'c7000000-0000-4000-8000-000000000001' then raise exception 'FAIL accept shape %', r; end if;
  begin perform public.accept_guardian_invite(repeat('ab',32)); raise exception 'FAIL code reusable';
  exception when invalid_parameter_value then null; end;
end $t$;
reset role;
do $t$ begin
  if (select status from public.guardian_links where id='c7000000-0000-4000-8000-000000000001') <> 'active' then raise exception 'FAIL link not active'; end if;
  if has_function_privilege('anon','public.accept_guardian_invite(text)','execute') then raise exception 'FAIL anon execute'; end if;
  if pg_get_function_result('public.accept_guardian_invite(text)'::regprocedure) <> 'jsonb' then raise exception 'FAIL return type'; end if;
end $t$;
select 'ACCEPT_GUARDIAN_INVITE_TESTS_PASS' result;
