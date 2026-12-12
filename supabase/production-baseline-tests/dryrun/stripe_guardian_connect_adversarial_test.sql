-- Adversarial behaviour tests for 20261205133200_stripe_guardian_owned_connect_v1.
-- Run on the TEST project only, inside: begin; <migration>; <this file>; rollback;
-- Fixtures are synthetic @qa.mortapp.org users. Nothing is committed.
create table public.zz_results(n serial, name text, outcome text);
grant all on public.zz_results to public; grant all on sequence public.zz_results_n_seq to public;

set local session_replication_role = replica;
insert into auth.users(id, instance_id, aud, role, email, email_confirmed_at, created_at, updated_at) values
 ('a0000000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','teen1@qa.mortapp.org',now(),now(),now()),
 ('a0000000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','guard1@qa.mortapp.org',now(),now(),now()),
 ('a0000000-0000-4000-8000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','guard2@qa.mortapp.org',now(),now(),now()),
 ('a0000000-0000-4000-8000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','adult1@qa.mortapp.org',now(),now(),now()),
 ('a0000000-0000-4000-8000-000000000005','00000000-0000-0000-0000-000000000000','authenticated','authenticated','teen2@qa.mortapp.org',now(),now(),now()),
 ('a0000000-0000-4000-8000-000000000006','00000000-0000-0000-0000-000000000000','authenticated','authenticated','teen3@qa.mortapp.org',now(),now(),now());
insert into public.profiles(id, role, account_status, display_name, date_of_birth, verification_status) values
 ('a0000000-0000-4000-8000-000000000001','teen','active','Teen One',(current_date - interval '15 years')::date,'approved'),
 ('a0000000-0000-4000-8000-000000000002','guardian','active','Guard One',(current_date - interval '40 years')::date,'approved'),
 ('a0000000-0000-4000-8000-000000000003','guardian','active','Guard Two',(current_date - interval '41 years')::date,'approved'),
 ('a0000000-0000-4000-8000-000000000004','adult','active','Adult One',(current_date - interval '30 years')::date,'approved'),
 ('a0000000-0000-4000-8000-000000000005','teen','active','Teen Two',(current_date - interval '16 years')::date,'approved'),
 ('a0000000-0000-4000-8000-000000000006','teen','active','Teen Three',(current_date - interval '14 years')::date,'approved')
on conflict (id) do update set role=excluded.role, account_status=excluded.account_status, display_name=excluded.display_name,
  date_of_birth=excluded.date_of_birth, verification_status=excluded.verification_status;
insert into public.verification_cases(user_id, verification_type, status) values
 ('a0000000-0000-4000-8000-000000000002','identity','verified'),('a0000000-0000-4000-8000-000000000002','age','verified'),
 ('a0000000-0000-4000-8000-000000000003','identity','verified'),('a0000000-0000-4000-8000-000000000003','age','verified');
insert into public.guardian_links(id, teen_user_id, guardian_user_id, status, initiated_by, teen_consent_at, guardian_consent_at) values
 ('b0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002','active','a0000000-0000-4000-8000-000000000001',now(),now()),
 ('b0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000005','a0000000-0000-4000-8000-000000000003','active','a0000000-0000-4000-8000-000000000005',now(),now());
set local session_replication_role = origin;

create function public.zz_as(p_uid text, p_role text) returns void language plpgsql as $f$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', p_role)::text, true);
  perform set_config('request.jwt.claim.sub', coalesce(p_uid,''), true);
  perform set_config('request.jwt.claim.role', p_role, true);
end $f$;
grant execute on function public.zz_as(text,text) to public;

-- expect(name, sql, expected error substring or 'OK')
create function public.zz_expect(p_name text, p_sql text, p_expect text) returns void language plpgsql as $f$
declare v text;
begin
  begin execute p_sql; v := 'OK'; exception when others then v := sqlerrm; end;
  insert into public.zz_results(name, outcome) values (p_name, case when position(p_expect in v) > 0 then 'pass' else 'FAIL got: '||v end);
end $f$;
grant execute on function public.zz_expect(text,text,text) to public;

-- helpers for state shared across roles
create table public.zz_state(k text primary key, v uuid); grant all on public.zz_state to public;

-- ids: T1=..01 teen, G1=..02 guardian, G2=..03 other guardian, A1=..04 adult, T2=..05 teen; L1=T1-G1, L2=T2-G2
-- 1. anonymous / wrong actors
set local role anon; select public.zz_as(null,'anon');
select public.zz_expect('anon cannot request setup', $q$select public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')$q$, 'permission denied');
reset role;
set local role authenticated;
select public.zz_as('a0000000-0000-4000-8000-000000000004','authenticated');
select public.zz_expect('adult cannot request teen setup', $q$select public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')$q$, 'eligible_teen_required');
select public.zz_as('a0000000-0000-4000-8000-000000000005','authenticated');
select public.zz_expect('teen cannot use another teen''s guardian link', $q$select public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')$q$, 'active_mutual_guardian_link_required');
select public.zz_as('a0000000-0000-4000-8000-000000000001','authenticated');
select public.zz_expect('controls off blocks setup', $q$select public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')$q$, 'stripe_connected_onboarding_disabled');
select public.zz_expect('live environment refused in sandbox mode', $q$select public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','live')$q$, 'stripe_environment_mismatch');
select public.zz_expect('authenticated cannot read authorization table', $q$select count(*) from private.stripe_guardian_payment_authorizations$q$, 'permission denied');
select public.zz_expect('authenticated cannot call service prepare', $q$select public.stripe_server_prepare_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test')$q$, 'permission denied');
select public.zz_expect('authenticated cannot call legacy teen-owned prepare', $q$select public.stripe_server_prepare_connected_account('a0000000-0000-4000-8000-000000000001','test')$q$, 'permission denied');
reset role;

-- enable sandbox QA controls (test project, rolled back)
set local session_replication_role = replica;
update private.stripe_runtime_controls set stripe_connected_onboarding_enabled=true, connected_accounts_approved=true,
  sandbox_provider_qa_approved=true, stripe_transfers_enabled=true, payouts_approved=true where singleton;
set local session_replication_role = origin;

-- 2. request, idempotency, accept boundaries
set local role authenticated;
select public.zz_as('a0000000-0000-4000-8000-000000000001','authenticated');
insert into public.zz_state values ('X', (public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')->>'authorization_id')::uuid);
select public.zz_expect('duplicate request returns existing', $q$do $d$ begin if (public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')->>'authorization_id')::uuid <> (select v from public.zz_state where k='X') then raise exception 'new_row_created'; end if; end $d$$q$, 'OK');
select public.zz_expect('teen cannot accept own request', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='X'),'mort_guardian_connect_v2_2026-12-05')$q$, 'guardian_authorization_actor_required');
select public.zz_as('a0000000-0000-4000-8000-000000000003','authenticated');
select public.zz_expect('unrelated guardian cannot accept', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='X'),'mort_guardian_connect_v2_2026-12-05')$q$, 'guardian_authorization_actor_required');
select public.zz_as('a0000000-0000-4000-8000-000000000004','authenticated');
select public.zz_expect('unrelated adult cannot revoke', $q$select public.revoke_stripe_guardian_payment_setup((select v from public.zz_state where k='X'))$q$, 'payment_authorization_party_required');
select public.zz_as('a0000000-0000-4000-8000-000000000002','authenticated');
select public.zz_expect('stale consent version rejected', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='X'),'mort_guardian_connect_v1_old')$q$, 'consent_version_mismatch');
reset role;
set local role service_role; select public.zz_as(null,'service_role');
select public.zz_expect('service prepare before guardian accept', $q$select public.stripe_server_prepare_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test')$q$, 'payment_specific_guardian_consent_required');
select public.zz_expect('legacy teen-owned prepare refused for service', $q$select public.stripe_server_prepare_connected_account('a0000000-0000-4000-8000-000000000001','test')$q$, 'guardian_owned_connect_required');
reset role;
set local role authenticated; select public.zz_as('a0000000-0000-4000-8000-000000000002','authenticated');
select public.zz_expect('guardian accepts', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='X'),'mort_guardian_connect_v2_2026-12-05')$q$, 'OK');
select public.zz_expect('replayed accept rejected', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='X'),'mort_guardian_connect_v2_2026-12-05')$q$, 'payment_authorization_not_pending');
reset role;

-- 3. service records guardian-owned account; resolver; conflicts
set local role service_role; select public.zz_as(null,'service_role');
select public.zz_expect('record guardian-owned account', $q$select public.stripe_server_record_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test','acct_QAguard1')$q$, 'OK');
select public.zz_expect('idempotent replay of record', $q$select public.stripe_server_record_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test','acct_QAguard1')$q$, 'OK');
select public.zz_expect('different provider account for same guardian rejected', $q$select public.stripe_server_record_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test','acct_QAother')$q$, 'guardian_connected_account_reference_conflict');
select public.zz_expect('malformed provider id rejected', $q$select public.stripe_server_record_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test','not-an-acct')$q$, 'provider_account_reference_required');
select public.zz_expect('guardian swap: G2 cannot be recorded for T1', $q$select public.stripe_server_prepare_guardian_connected_account('a0000000-0000-4000-8000-000000000003','a0000000-0000-4000-8000-000000000001','test')$q$, 'active_mutual_guardian_link_required');
select public.zz_expect('resolver returns guardian account', $q$do $d$ begin if (private.stripe_connected_account_for_teen('a0000000-0000-4000-8000-000000000001','test')).user_id is distinct from 'a0000000-0000-4000-8000-000000000002' then raise exception 'not_resolved'; end if; end $d$$q$, 'OK');
reset role;
set local role authenticated; select public.zz_as('a0000000-0000-4000-8000-000000000001','authenticated');
select public.zz_expect('authenticated cannot call resolver', $q$select private.stripe_connected_account_for_teen('a0000000-0000-4000-8000-000000000001','test')$q$, 'permission denied');
reset role;

-- 4. relationship changes block transfers (resolver returns null)
create function public.zz_resolves(p_teen uuid) returns boolean language plpgsql as $f$
declare r boolean; begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true); perform set_config('request.jwt.claim.role','service_role',true);
  r := (private.stripe_connected_account_for_teen(p_teen,'test')).id is not null; return r; end $f$;
update public.guardian_links set status='revoked', revoked_at=now(), revoked_by='a0000000-0000-4000-8000-000000000001' where id='b0000000-0000-4000-8000-000000000001';
insert into public.zz_results(name,outcome) select 'guardian link revoked -> no transfer recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved' else 'pass' end;
update public.guardian_links set status='active', revoked_at=null, revoked_by=null where id='b0000000-0000-4000-8000-000000000001';
insert into public.zz_results(name,outcome) select 'link restored -> recipient resolves', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'pass' else 'FAIL not resolved' end;
update public.profiles set account_status='suspended' where id='a0000000-0000-4000-8000-000000000002';
insert into public.zz_results(name,outcome) select 'guardian suspended -> no recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved' else 'pass' end;
update public.profiles set account_status='active' where id='a0000000-0000-4000-8000-000000000002';
update public.verification_cases set expires_at=now()-interval '1 day' where user_id='a0000000-0000-4000-8000-000000000002' and verification_type='identity';
insert into public.zz_results(name,outcome) select 'guardian identity expired -> no recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved' else 'pass' end;
update public.verification_cases set expires_at=null where user_id='a0000000-0000-4000-8000-000000000002';
set local session_replication_role = replica;
update public.profiles set date_of_birth=(current_date - interval '18 years' - interval '1 day')::date where id='a0000000-0000-4000-8000-000000000001';
set local session_replication_role = origin;
insert into public.zz_results(name,outcome) select 'teen aged out -> no recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved' else 'pass' end;
set local session_replication_role = replica;
update public.profiles set date_of_birth=(current_date - interval '15 years')::date where id='a0000000-0000-4000-8000-000000000001';
set local session_replication_role = origin;

set local session_replication_role = replica;
update public.profiles set verification_status='verified' where id='a0000000-0000-4000-8000-000000000002';
set local session_replication_role = origin;
insert into public.zz_results(name,outcome) select 'guardian with reviewer status verified resolves', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'pass' else 'FAIL not resolved' end;
set local session_replication_role = replica;
update public.profiles set verification_status='rejected' where id='a0000000-0000-4000-8000-000000000002';
set local session_replication_role = origin;
insert into public.zz_results(name,outcome) select 'guardian verification rejected -> no recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved' else 'pass' end;
set local session_replication_role = replica;
update public.profiles set verification_status='approved' where id='a0000000-0000-4000-8000-000000000002';
set local session_replication_role = origin;

-- 5. teen-owned account never resolves
set local session_replication_role = replica;
insert into private.stripe_connected_accounts(user_id, environment, provider_account_id, onboarding_status, details_submitted, payouts_enabled, transfers_capability_status, requirements_status)
values ('a0000000-0000-4000-8000-000000000005','test','acct_QAteenowned','complete',true,true,'active','satisfied');
set local session_replication_role = origin;
insert into public.zz_results(name,outcome) select 'teen-owned connected account is never a recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000005') then 'FAIL resolved' else 'pass' end;

-- 6. multi-teen guardian mapping blocked
insert into public.guardian_links(id, teen_user_id, guardian_user_id, status, initiated_by, teen_consent_at, guardian_consent_at)
values ('b0000000-0000-4000-8000-000000000003','a0000000-0000-4000-8000-000000000006','a0000000-0000-4000-8000-000000000002','active','a0000000-0000-4000-8000-000000000006',now(),now());
set local role authenticated; select public.zz_as('a0000000-0000-4000-8000-000000000006','authenticated');
insert into public.zz_state values ('Y', (public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000003','test')->>'authorization_id')::uuid);
select public.zz_as('a0000000-0000-4000-8000-000000000002','authenticated');
select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='Y'),'mort_guardian_connect_v2_2026-12-05');
reset role;
set local role service_role; select public.zz_as(null,'service_role');
select public.zz_expect('guardian cannot map a second teen', $q$select public.stripe_server_prepare_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000006','test')$q$, 'guardian_multi_teen_account_mapping_not_approved');
reset role;

-- 7. consent revocation and reauthorization
set local role authenticated; select public.zz_as('a0000000-0000-4000-8000-000000000001','authenticated');
select public.zz_expect('teen revokes payment consent', $q$select public.revoke_stripe_guardian_payment_setup((select v from public.zz_state where k='X'))$q$, 'OK');
reset role;
insert into public.zz_results(name,outcome) select 'revoked consent -> no recipient', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved' else 'pass' end;
insert into public.zz_results(name,outcome) select 'mapping marked revoked', case when (select status from private.stripe_guardian_recipient_mappings where authorization_id=(select v from public.zz_state where k='X'))='revoked' then 'pass' else 'FAIL' end;
set local role service_role; select public.zz_as(null,'service_role');
select public.zz_expect('prepare after revocation refused', $q$select public.stripe_server_prepare_guardian_connected_account('a0000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000001','test')$q$, 'payment_specific_guardian_consent_required');
reset role;
set local role authenticated; select public.zz_as('a0000000-0000-4000-8000-000000000002','authenticated');
select public.zz_expect('revoked authorization cannot be re-accepted', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='X'),'mort_guardian_connect_v2_2026-12-05')$q$, 'payment_authorization_not_pending');
select public.zz_as('a0000000-0000-4000-8000-000000000001','authenticated');
insert into public.zz_state values ('Z', (public.request_stripe_guardian_payment_setup('b0000000-0000-4000-8000-000000000001','test')->>'authorization_id')::uuid);
insert into public.zz_results(name,outcome) select 'reauthorization creates a new authorization', case when (select v from public.zz_state where k='Z') <> (select v from public.zz_state where k='X') then 'pass' else 'FAIL reused' end;
select public.zz_as('a0000000-0000-4000-8000-000000000002','authenticated');
select public.zz_expect('guardian re-accepts', $q$select public.accept_stripe_guardian_payment_setup((select v from public.zz_state where k='Z'),'mort_guardian_connect_v2_2026-12-05')$q$, 'OK');
reset role;
insert into public.zz_results(name,outcome) select 'no recipient until new mapping recorded', case when public.zz_resolves('a0000000-0000-4000-8000-000000000001') then 'FAIL resolved via old mapping' else 'pass' end;

-- 8. audit trail
insert into public.zz_results(name,outcome) select 'audit events recorded (request/accept/revoke/record)',
  case when (select count(distinct event_type) from private.stripe_financial_audit_events where event_type in ('guardian_payment_setup_requested','guardian_payment_setup_accepted','guardian_payment_setup_revoked','guardian_owned_connected_account_recorded')) = 4 then 'pass' else 'FAIL' end;

select name, outcome from public.zz_results order by n;
