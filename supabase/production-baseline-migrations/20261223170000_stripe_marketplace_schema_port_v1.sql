-- Additive production-baseline port of the private Stripe marketplace schema.
-- Production currently has only the assignment PaymentIntent tables. This
-- migration creates missing private objects and compatibility columns without
-- dropping production tables, rewriting assignment-payment RPCs, or enabling
-- any Stripe runtime control. Live flags stay at their existing values.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

-- Compatibility columns so generic-chain Stripe RPCs can run against the
-- production control row. Existing production column names are preserved.
alter table private.stripe_runtime_controls
  add column if not exists stripe_payments_enabled boolean,
  add column if not exists stripe_connected_onboarding_enabled boolean,
  add column if not exists stripe_job_funding_enabled boolean,
  add column if not exists stripe_transfers_enabled boolean,
  add column if not exists stripe_refunds_enabled boolean,
  add column if not exists stripe_live_mode_enabled boolean,
  add column if not exists sandbox_provider_qa_approved boolean not null default false,
  add column if not exists adult_service_fee_bps integer not null default 0,
  add column if not exists adult_service_fee_fixed_cents integer not null default 0,
  add column if not exists updated_by uuid;

update private.stripe_runtime_controls
   set stripe_payments_enabled = coalesce(stripe_payments_enabled, payments_enabled, false),
       stripe_connected_onboarding_enabled = coalesce(stripe_connected_onboarding_enabled, connected_onboarding_enabled, false),
       stripe_job_funding_enabled = coalesce(stripe_job_funding_enabled, job_funding_enabled, false),
       stripe_transfers_enabled = coalesce(stripe_transfers_enabled, transfers_enabled, false),
       stripe_refunds_enabled = coalesce(stripe_refunds_enabled, refunds_enabled, false),
       stripe_live_mode_enabled = coalesce(stripe_live_mode_enabled, live_mode_enabled, false)
 where singleton;

alter table private.stripe_runtime_controls
  alter column stripe_payments_enabled set default false,
  alter column stripe_connected_onboarding_enabled set default false,
  alter column stripe_job_funding_enabled set default false,
  alter column stripe_transfers_enabled set default false,
  alter column stripe_refunds_enabled set default false,
  alter column stripe_live_mode_enabled set default false;

alter table private.stripe_connected_accounts
  add column if not exists account_configuration text not null default 'stripe_hosted_connect',
  add column if not exists guardian_requirement_status text not null default 'provider_managed_unknown',
  add column if not exists disabled_reason_code text,
  add column if not exists disconnected_at timestamptz;

alter table private.stripe_webhook_events
  add column if not exists observation_resource_key text,
  add column if not exists processing_lease_token uuid,
  add column if not exists processing_lease_until timestamptz;

create or replace function private.stripe_environment_for_mode(p_mode text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_mode when 'sandbox' then 'test' when 'live' then 'live' else null end
$$;
revoke all on function private.stripe_environment_for_mode(text) from public, anon, authenticated;
grant execute on function private.stripe_environment_for_mode(text) to service_role;

create table if not exists private.stripe_financial_policy_versions (
  id uuid primary key default gen_random_uuid(),
  environment text not null check (environment in ('test', 'live')),
  policy_kind text not null,
  scope_key text not null default 'global',
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  version text not null,
  effective_at timestamptz not null default now(),
  expires_at timestamptz,
  active boolean not null default false,
  retired_at timestamptz,
  quote_ttl_seconds integer,
  configuration jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- Marketplace obligation/dispute tables used by guardian-owned Connect RPCs.
-- Created only when absent so a later generic-chain object is never replaced.
create table if not exists public.job_payment_obligations (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid,
  contract_version_id uuid,
  obligated_poster_id uuid,
  worker_id uuid,
  amount_cents integer,
  currency_code text default 'USD',
  status text default 'pending_release',
  became_due_at timestamptz
);
create table if not exists public.payment_disputes (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid,
  status text
);
create table if not exists public.payment_dispute_decisions (
  id uuid primary key default gen_random_uuid()
);
create table if not exists public.payment_dispute_timeline (
  id uuid primary key default gen_random_uuid(),
  dispute_id uuid,
  actor_id uuid,
  event_type text,
  event_summary text
);
create table if not exists public.applications (
  id uuid primary key default gen_random_uuid(),
  status text,
  updated_at timestamptz default now()
);
create table if not exists public.job_arrival_handshakes (
  application_id uuid primary key,
  execution_state text,
  updated_at timestamptz default now()
);
alter table public.profiles add column if not exists is_test_account boolean not null default false;

create table if not exists private.stripe_job_funding_quotes (
  id uuid primary key default gen_random_uuid(),
  environment text not null check (environment in ('test', 'live')),
  payer_id uuid,
  worker_id uuid,
  job_id uuid,
  contract_id uuid,
  contract_version_id uuid,
  obligation_id uuid,
  base_pay_cents integer,
  service_fee_cents integer,
  authoritative_total_cents integer,
  currency_code text,
  financial_policy_version_id uuid,
  fair_pay_policy_version_id uuid,
  fair_pay_decision text,
  connected_account_id uuid,
  connected_account_readiness text,
  payment_eligibility boolean,
  provider_availability text,
  request_id uuid,
  request_payload_sha256 text,
  state text default 'ACTIVE',
  consumed_request_id uuid,
  created_at timestamptz not null default now(),
  expires_at timestamptz,
  consumed_at timestamptz,
  superseded_at timestamptz,
  expired_at timestamptz,
  superseded_by_quote_id uuid
);

create table if not exists private.stripe_job_payment_intents (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid references public.job_contracts(id) on delete restrict,
  contract_version_id uuid references public.job_contract_versions(id) on delete restrict,
  obligation_id uuid,
  adult_id uuid references auth.users(id) on delete restrict,
  teen_id uuid references auth.users(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  operation_version integer not null default 1,
  earnings_amount_cents integer not null default 0,
  service_fee_cents integer not null default 0,
  total_amount_cents integer not null default 0,
  currency_code text not null default 'USD' check (currency_code ~ '^[A-Z]{3}$'),
  provider_customer_id text,
  provider_payment_intent_id text,
  provider_charge_id text,
  transfer_group text,
  idempotency_key text,
  status text not null default 'unfunded',
  normalized_state text,
  captured_amount_cents integer,
  last_failure_code text,
  funded_at timestamptz,
  canceled_at timestamptz,
  last_synchronized_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists private.stripe_job_payment_attempts (
  id uuid primary key default gen_random_uuid(),
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete cascade,
  request_id uuid not null,
  initiated_by uuid references auth.users(id) on delete restrict,
  outcome text not null default 'prepared',
  safe_failure_code text,
  created_at timestamptz not null default now()
);

create table if not exists private.stripe_job_transfers (
  id uuid primary key default gen_random_uuid(),
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  provider_transfer_id text,
  provider_source_charge_id text,
  idempotency_key text not null,
  eligibility_path text not null default 'mutual_completion_confirmed',
  status text not null default 'pending' check (status in ('pending', 'created', 'paid', 'failed', 'reversed', 'partially_reversed')),
  amount_reversed_cents integer not null default 0,
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  transferred_at timestamptz,
  reversed_at timestamptz,
  unique (payment_intent_id),
  unique (environment, provider_transfer_id),
  unique (environment, idempotency_key)
);

create table if not exists private.stripe_job_refunds (
  id uuid primary key default gen_random_uuid(),
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete restrict,
  requested_by uuid references auth.users(id) on delete set null,
  environment text not null check (environment in ('test', 'live')),
  amount_cents integer not null check (amount_cents > 0),
  provider_refund_id text,
  idempotency_key text not null,
  reason_code text not null,
  status text not null default 'pending' check (status in ('pending', 'succeeded', 'failed', 'canceled')),
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (environment, provider_refund_id),
  unique (environment, idempotency_key)
);

create table if not exists private.stripe_job_disputes (
  id uuid primary key default gen_random_uuid(),
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  provider_dispute_id text not null,
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  status text not null check (status in ('warning_received', 'needs_response', 'under_review', 'won', 'lost', 'funds_withdrawn', 'funds_reinstated', 'closed')),
  reason_code text,
  evidence_due_at timestamptz,
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (environment, provider_dispute_id)
);

create table if not exists private.stripe_payout_events (
  id uuid primary key default gen_random_uuid(),
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  provider_payout_id text not null,
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  status text not null check (status in ('pending', 'in_transit', 'paid', 'failed', 'canceled')),
  destination_type text,
  destination_last4 text,
  arrival_at timestamptz,
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (environment, provider_payout_id)
);

create table if not exists private.stripe_reconciliation_runs (
  id uuid primary key default gen_random_uuid(),
  environment text not null check (environment in ('test', 'live')),
  scope text not null check (scope in ('payment', 'connected_account', 'payout', 'stale_records', 'ledger')),
  subject_reference uuid,
  status text not null check (status in ('started', 'matched', 'corrected', 'needs_review', 'failed')),
  safe_result_code text,
  started_at timestamptz not null default now(),
  completed_at timestamptz
);

create table if not exists private.stripe_financial_role_assignments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role_key text not null check (role_key in ('payment_support', 'payment_reviewer', 'payment_operations', 'financial_admin', 'super_admin')),
  reason text not null,
  assigned_by uuid not null references auth.users(id) on delete restrict,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists private.stripe_financial_audit_events (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references auth.users(id) on delete set null,
  environment text check (environment in ('test', 'live')),
  event_type text not null,
  subject_type text not null,
  subject_id uuid,
  safe_reason_code text,
  field_names text[] not null default '{}',
  created_at timestamptz not null default now()
);

create table if not exists private.stripe_connected_account_requirements (
  id uuid primary key default gen_random_uuid(),
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete cascade,
  requirement_category text not null,
  requirement_code text not null,
  observed_at timestamptz not null default now(),
  resolved_at timestamptz
);

create table if not exists private.stripe_account_onboarding_sessions (
  id uuid primary key default gen_random_uuid(),
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  status text not null default 'created',
  expires_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists private.stripe_saved_payment_consents (
  id uuid primary key default gen_random_uuid(),
  adult_id uuid not null references auth.users(id) on delete cascade,
  contract_id uuid not null references public.job_contracts(id) on delete restrict,
  consent_version text not null,
  consent_text_hash text not null,
  purpose text not null default 'reuse_for_adult_initiated_future_payment_sheet',
  consented_at timestamptz not null default now(),
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists private.stripe_payment_resolutions (
  id uuid primary key default gen_random_uuid(),
  environment text not null check (environment in ('test', 'live')),
  resolution_source text not null default 'normal_completion',
  contract_id uuid not null references public.job_contracts(id) on delete restrict,
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete restrict,
  dispute_id uuid,
  decision_id uuid,
  eligibility_path text not null default 'mutual_completion_confirmed',
  transfer_amount_cents integer not null default 0,
  refund_amount_cents integer not null default 0,
  currency_code text not null default 'USD',
  status text not null default 'reviewed_pending_financial_execution',
  reviewer_id uuid references auth.users(id) on delete restrict,
  financial_operator_id uuid references auth.users(id) on delete restrict,
  review_request_id uuid not null default gen_random_uuid(),
  execution_request_id uuid,
  provider_transfer_id text,
  provider_refund_id text,
  transfer_idempotency_key text not null default 'pending',
  refund_idempotency_key text,
  safe_failure_code text,
  reviewed_at timestamptz not null default now(),
  executed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists private.stripe_job_settlements (
  id uuid primary key default gen_random_uuid(),
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete restrict,
  funding_quote_id uuid references private.stripe_job_funding_quotes(id) on delete restrict,
  contract_id uuid references public.job_contracts(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  policy_version_id uuid references private.stripe_financial_policy_versions(id) on delete restrict,
  funded_base_cents integer not null default 0,
  compensated_base_cents integer not null default 0,
  base_refund_cents integer not null default 0,
  service_fee_cents integer not null default 0,
  service_fee_refund_cents integer not null default 0,
  currency_code text not null default 'USD',
  decision_reason_code text not null default 'ported',
  decision_source text not null default 'policy',
  outcome_code text not null default 'ported',
  authoritative_facts jsonb not null default '{}'::jsonb,
  finalized_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (payment_intent_id)
);

create table if not exists private.stripe_financial_ledger_events (
  id uuid primary key default gen_random_uuid(),
  settlement_id uuid references private.stripe_job_settlements(id) on delete restrict,
  payment_intent_id uuid references private.stripe_job_payment_intents(id) on delete restrict,
  contract_id uuid references public.job_contracts(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  event_type text not null,
  component text not null default 'base',
  amount_cents integer not null default 0,
  direction text not null default 'credit',
  currency_code text not null default 'USD',
  immutable_metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists private.stripe_tip_attempts (
  id uuid primary key default gen_random_uuid(),
  settlement_id uuid not null references private.stripe_job_settlements(id) on delete restrict,
  job_id uuid not null references public.jobs(id) on delete restrict,
  payer_id uuid not null references auth.users(id) on delete restrict,
  worker_id uuid not null references auth.users(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  policy_version_id uuid not null references private.stripe_financial_policy_versions(id) on delete restrict,
  amount_cents integer not null check (amount_cents > 0),
  teen_amount_cents integer not null,
  mort_fee_cents integer not null default 0,
  currency_code text not null default 'USD',
  request_id uuid not null,
  idempotency_key text not null,
  provider_customer_id text,
  provider_payment_intent_id text,
  provider_transfer_id text,
  normalized_state text not null default 'READY',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (environment, request_id),
  unique (environment, idempotency_key)
);

create table if not exists private.stripe_tip_transfers (
  id uuid primary key default gen_random_uuid(),
  tip_attempt_id uuid not null references private.stripe_tip_attempts(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null default 'USD',
  provider_transfer_id text,
  idempotency_key text not null,
  status text not null default 'pending',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tip_attempt_id),
  unique (environment, idempotency_key),
  unique (environment, provider_transfer_id)
);

create table if not exists private.stripe_webhook_observations (
  environment text not null check (environment in ('test', 'live')),
  resource_key text not null,
  state_sha256 text not null,
  last_applied_at timestamptz not null default now(),
  primary key (environment, resource_key)
);

create table if not exists private.stripe_financial_incidents (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null,
  environment text not null check (environment in ('test', 'live')),
  category text not null,
  severity text not null,
  subject_type text not null,
  subject_id uuid,
  amount_cents integer,
  currency_code text,
  safe_code text not null,
  payload_sha256 text not null,
  status text not null default 'open',
  requires_two_person_review boolean not null default true,
  detected_at timestamptz not null default now(),
  unique (environment, request_id)
);

create or replace function private.has_stripe_financial_role(p_user_id uuid, p_role_keys text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null and exists (
    select 1 from private.stripe_financial_role_assignments assignment
    where assignment.user_id = p_user_id
      and assignment.role_key = any(p_role_keys)
      and assignment.revoked_at is null
      and assignment.expires_at > now()
  )
$$;
revoke all on function private.has_stripe_financial_role(uuid, text[]) from public, anon, authenticated;
grant execute on function private.has_stripe_financial_role(uuid, text[]) to service_role;

do $$
declare
  tbl text;
begin
  foreach tbl in array array[
    'stripe_financial_policy_versions', 'stripe_job_funding_quotes',
    'stripe_job_payment_intents', 'stripe_job_payment_attempts',
    'stripe_job_transfers', 'stripe_job_refunds', 'stripe_job_disputes',
    'stripe_payout_events', 'stripe_reconciliation_runs',
    'stripe_financial_role_assignments', 'stripe_financial_audit_events',
    'stripe_connected_account_requirements', 'stripe_account_onboarding_sessions',
    'stripe_saved_payment_consents', 'stripe_payment_resolutions',
    'stripe_job_settlements', 'stripe_financial_ledger_events',
    'stripe_tip_attempts', 'stripe_tip_transfers', 'stripe_webhook_observations',
    'stripe_financial_incidents'
  ]
  loop
    execute format('alter table private.%I enable row level security', tbl);
    execute format('alter table private.%I force row level security', tbl);
    execute format('revoke all on private.%I from public, anon, authenticated', tbl);
    execute format('grant select, insert, update, delete on private.%I to service_role', tbl);
  end loop;
end;
$$;
