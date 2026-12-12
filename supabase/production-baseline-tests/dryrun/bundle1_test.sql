set local role anon;
do $t$
declare fn text;
begin
  foreach fn in array array[
    'select public.mort_security_self_check()',
    'select public.open_dispute_v1(gen_random_uuid(),''other'',''xxxxxxxxxxxx'')',
    'select public.resolve_dispute_v1(gen_random_uuid(),''resolved'',null)',
    'select public.submit_evidence_v1(''a'',''image/png'',1,null,null,''private'',null)',
    'select public.submit_review_v1(gen_random_uuid(),5)',
    'select public.submit_role_request_v1(''adult'')'] loop
    begin execute fn; raise exception 'FAIL anon still executes: %', fn;
    exception when insufficient_privilege then null; end;
  end loop;
  if public.get_account_deletion_receipt_status(repeat('a',64)) is not null then raise exception 'FAIL receipt returned data'; end if;
  if public.get_account_deletion_receipt_status('bad') is not null then raise exception 'FAIL receipt bad input'; end if;
end $t$;
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-000000000000","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.open_dispute_v1(gen_random_uuid(),'other','xxxxxxxxxxxx');
  if r->>'ok' <> 'false' then raise exception 'FAIL auth unknown user %', r; end if;
  r := public.mort_security_self_check();
  if r->>'code' <> 'admin_required' then raise exception 'FAIL self check %', r; end if;
end $t$;
reset role;
do $t$ begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.prosecdef and has_function_privilege('anon',p.oid,'execute')) then
    raise exception 'FAIL: anon-executable SECURITY DEFINER remains: %', (select string_agg(proname,',') from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.prosecdef and has_function_privilege('anon',p.oid,'execute'));
  end if;
end $t$;
select 'BUNDLE1_TESTS_PASS' as result;
