-- Guardian-owned Stripe Connect architecture.
-- This migration is PR-only until reviewed and replayed on an isolated Supabase branch.
-- Stripe connected_accounts.user_id is the LEGAL GUARDIAN account owner.
-- Teen marketplace identity is represented by the private mapping below.
-- Payment authorization is separate from the optional Guardian Mode link.

create table private.stripe_guardian_payment_authorizations (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_link_id uuid not null references public.guardian_links(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  consent_version text not null check (char_length(consent_version) between 8 and 120),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  consent_version constant text := 'mort_guardian_connect_v1_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, consent_version,
    'teen_requested', now(), now()
  )
  on conflict (teen_user_id, guardian_user_id, environment, consent_version)
  do update set status = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then 'teen_requested'
      else private.stripe_guardian_payment_authorizations.status end,
    teen_requested_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then now()
      else private.stripe_guardian_payment_authorizations.teen_requested_at end,
    guardian_accepted_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_at end,
    guardian_accepted_by = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_by end,
    revoked_at = null, revoked_by = null, updated_at = now()
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved' or not exists (
    select 1 from public.identity_verifications verification
     where verification.user_id = guardian.id
       and verification.account_role = 'guardian'
       and verification.status = 'verified'
       and verification.age_band = 'adult_18_plus'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(), updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved' or not exists (
    select 1 from public.identity_verifications verification
     where verification.user_id = guardian.id
       and verification.account_role = 'guardian'
       and verification.status = 'verified'
       and verification.age_band = 'adult_18_plus'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment private.stripe_job_payment_intents%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied', false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.identity_verifications verification
     where verification.user_id = guardian_id
       and verification.account_role = 'guardian'
       and verification.status = 'verified'
       and verification.age_band = 'adult_18_plus'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and (
      authorization.status = 'teen_requested'
      or not exists (
        select 1
          from private.stripe_guardian_recipient_mappings mapping
          join private.stripe_connected_accounts connected
            on connected.id = mapping.connected_account_id
           and connected.user_id = guardian_id
           and connected.environment = mapping.environment
         where mapping.authorization_id = authorization.id
           and mapping.status = 'active'
           and mapping.revoked_at is null
           and connected.onboarding_status = 'complete'
           and connected.details_submitted
           and connected.payouts_enabled
           and connected.transfers_capability_status = 'active'
           and connected.requirements_status = 'satisfied'
      )
    )
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;
