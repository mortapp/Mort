-- Adversarial tests for reversal, deauthorization, negative-balance review,
-- reconciliation discrepancy/stuck-lease detection, and age-18 freeze.
-- Run inside begin; ... rollback; after the completion migration.
create table if not exists public.zz_completion_results(n serial, name text, outcome text);
grant all on public.zz_completion_results to public;
grant all on sequence public.zz_completion_results_n_seq to public;

create or replace function public.zz_completion_expect(p_name text, p_sql text, p_expect text)
returns void language plpgsql as $f$
declare v text;
begin
  begin execute p_sql; v := 'OK'; exception when others then v := sqlerrm; end;
  insert into public.zz_completion_results(name, outcome)
  values (p_name, case when position(p_expect in v) > 0 then 'pass' else 'FAIL got: '||v end);
end $f$;

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}', true);
select set_config('request.jwt.claim.role','service_role', true);

select public.zz_completion_expect(
  'anon/authenticated cannot prepare reversal',
  $q$select public.stripe_server_prepare_transfer_reversal_v1('test','tr_missing',100,'post_transfer_refund','a0000000-0000-4000-8000-000000000002')$q$,
  'payment_operations_role_required'
);

select public.zz_completion_expect(
  'age-18 freeze requires a teen profile',
  $q$select public.stripe_server_freeze_age18_guardian_mapping_v1('00000000-0000-4000-8000-000000000099','test')$q$,
  'teen_profile_required'
);

select public.zz_completion_expect(
  'deauthorization rejects malformed account ids',
  $q$select public.stripe_server_record_account_deauthorized_v1('test','not-an-account')$q$,
  'provider_account_reference_required'
);

select public.zz_completion_expect(
  'reconciliation claim rejects unknown scope',
  $q$select public.stripe_server_claim_reconciliation_v1(gen_random_uuid(),'test','unknown_scope')$q$,
  'reconciliation_claim_invalid'
);

do $d$
declare
  claimed jsonb;
  stuck jsonb;
  snap jsonb;
begin
  claimed := public.stripe_server_claim_reconciliation_v1(
    '11111111-1111-4111-8111-111111111111', 'test', 'ledger'
  );
  insert into public.zz_completion_results(name, outcome)
  values ('ledger reconciliation claim succeeds', case when claimed->>'claimed' = 'true' then 'pass' else 'FAIL '||claimed::text end);

  stuck := public.stripe_server_detect_stuck_webhook_leases_v1('test');
  insert into public.zz_completion_results(name, outcome)
  values ('stuck lease detector returns a count', case when stuck ? 'stuck_lease_count' then 'pass' else 'FAIL' end);

  snap := public.stripe_server_list_ledger_snapshot_v1('test');
  insert into public.zz_completion_results(name, outcome)
  values ('ledger snapshot includes required collections',
    case when snap ? 'payments' and snap ? 'transfers' and snap ? 'reversals'
      and snap ? 'refunds' and snap ? 'disputes' and snap ? 'payouts' then 'pass' else 'FAIL' end);
end $d$;

reset role;
set local role authenticated;
select public.zz_completion_expect(
  'authenticated cannot claim reconciliation',
  $q$select public.stripe_server_claim_reconciliation_v1(gen_random_uuid(),'test','ledger')$q$,
  'permission denied'
);
select public.zz_completion_expect(
  'authenticated cannot read reversal table',
  $q$select count(*) from private.stripe_transfer_reversals$q$,
  'permission denied'
);
reset role;

-- Age-18 freeze uses the synthetic teen fixture created by the guardian suite.
set local session_replication_role = replica;
update public.profiles
   set date_of_birth = (current_date - interval '18 years' - interval '1 day')::date
 where id = 'a0000000-0000-4000-8000-000000000001';
set local session_replication_role = origin;
set local role service_role;
select set_config('request.jwt.claim.role','service_role', true);
do $d$
declare frozen jsonb;
begin
  frozen := public.stripe_server_freeze_age18_guardian_mapping_v1(
    'a0000000-0000-4000-8000-000000000001', 'test'
  );
  insert into public.zz_completion_results(name, outcome)
  values (
    'age-18 freeze requires adult-account transition',
    case when frozen->>'frozen' = 'true' and frozen->>'requires_adult_account' = 'true'
      then 'pass' else 'FAIL '||frozen::text end
  );
  insert into public.zz_completion_results(name, outcome)
  values (
    'age-18 freeze blocks guardian-mapped recipient resolution',
    case when (private.stripe_connected_account_for_teen(
      'a0000000-0000-4000-8000-000000000001','test'
    )).id is null then 'pass' else 'FAIL resolved after freeze' end
  );
end $d$;
reset role;

select name, outcome from public.zz_completion_results order by n;
