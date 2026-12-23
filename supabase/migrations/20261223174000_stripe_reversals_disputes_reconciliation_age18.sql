-- Transfer reversals, dispute fund recovery, deauthorization, negative-balance
-- ops escalation, ledger reconciliation, and age-18 guardian-mapping freeze.
-- Additive only. Does not enable live Stripe controls.

create table if not exists private.stripe_transfer_reversals (
  id uuid primary key default gen_random_uuid(),
  environment text not null check (environment in ('test', 'live')),
  transfer_record_id uuid not null references private.stripe_job_transfers(id) on delete restrict,
  payment_intent_id uuid not null references private.stripe_job_payment_intents(id) on delete restrict,
  provider_transfer_id text not null check (provider_transfer_id ~ '^tr_[A-Za-z0-9]+$'),
  provider_reversal_id text check (provider_reversal_id is null or provider_reversal_id ~ '^trr_[A-Za-z0-9]+$'),
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  reason_code text not null check (reason_code ~ '^[a-z0-9_:-]{3,120}$'),
  idempotency_key text not null,
  status text not null default 'pending' check (status in ('pending', 'succeeded', 'failed', 'needs_review')),
  unrecovered_cents integer not null default 0 check (unrecovered_cents >= 0),
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (environment, idempotency_key),
  unique (environment, provider_reversal_id)
);

create table if not exists private.stripe_negative_balance_reviews (
  id uuid primary key default gen_random_uuid(),
  environment text not null check (environment in ('test', 'live')),
  connected_account_id uuid references private.stripe_connected_accounts(id) on delete restrict,
  payment_intent_id uuid references private.stripe_job_payment_intents(id) on delete restrict,
  reversal_id uuid references private.stripe_transfer_reversals(id) on delete restrict,
  unrecovered_cents integer not null check (unrecovered_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  losses_collector text not null default 'application' check (losses_collector = 'application'),
  status text not null default 'open' check (status in ('open', 'assigned', 'resolved', 'closed')),
  safe_reason_code text not null check (safe_reason_code ~ '^[a-z][a-z0-9_]{2,63}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists private.stripe_age18_transitions (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  environment text not null check (environment in ('test', 'live')),
  mapping_id uuid references private.stripe_guardian_recipient_mappings(id) on delete restrict,
  authorization_id uuid references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  status text not null default 'frozen' check (status in ('frozen', 'adult_account_required', 'completed')),
  frozen_at timestamptz not null default now(),
  completed_at timestamptz,
  unique (teen_user_id, environment)
);

alter table private.stripe_reconciliation_runs
  add column if not exists request_id uuid,
  add column if not exists processing_lease_token uuid,
  add column if not exists processing_lease_until timestamptz,
  add column if not exists attempt_count integer not null default 0,
  add column if not exists updated_at timestamptz not null default now(),
  add column if not exists discrepancy_count integer not null default 0,
  add column if not exists stuck_lease_count integer not null default 0;

alter table private.stripe_reconciliation_runs
  drop constraint if exists stripe_reconciliation_runs_scope_check;
alter table private.stripe_reconciliation_runs
  add constraint stripe_reconciliation_runs_scope_check
  check (scope in ('payment', 'connected_account', 'payout', 'stale_records', 'ledger'));

drop function if exists public.stripe_server_complete_reconciliation_v1(uuid, uuid, text, text);

alter table private.stripe_transfer_reversals enable row level security;
alter table private.stripe_transfer_reversals force row level security;
alter table private.stripe_negative_balance_reviews enable row level security;
alter table private.stripe_negative_balance_reviews force row level security;
alter table private.stripe_age18_transitions enable row level security;
alter table private.stripe_age18_transitions force row level security;
revoke all on private.stripe_transfer_reversals, private.stripe_negative_balance_reviews, private.stripe_age18_transitions
  from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_transfer_reversals, private.stripe_negative_balance_reviews, private.stripe_age18_transitions
  to service_role;

create or replace function public.stripe_server_prepare_transfer_reversal_v1(
  p_environment text,
  p_provider_transfer_id text,
  p_amount_cents integer,
  p_reason_code text,
  p_requested_by uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  reversal private.stripe_transfer_reversals%rowtype;
  remaining integer;
  key text;
begin
  perform private.require_stripe_service_role();
  if p_requested_by is null or not private.has_stripe_financial_role(
    p_requested_by, array['payment_operations', 'financial_admin']
  ) then
    raise exception 'payment_operations_role_required' using errcode = '42501';
  end if;
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  if p_reason_code is null or p_reason_code !~ '^[a-z0-9_:-]{3,120}$' then
    raise exception 'reversal_reason_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if p_environment = 'live' and (
    not coalesce(control.stripe_live_mode_enabled, control.live_mode_enabled, false)
    or not control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;
  select * into transfer from private.stripe_job_transfers
   where environment = p_environment and provider_transfer_id = p_provider_transfer_id
   for update;
  if transfer.id is null then raise exception 'stripe_transfer_not_found'; end if;
  remaining := transfer.amount_cents - coalesce(transfer.amount_reversed_cents, 0);
  if p_amount_cents is null or p_amount_cents <= 0 or p_amount_cents > remaining then
    raise exception 'reversal_amount_invalid';
  end if;
  key := p_environment || ':transfer-reversal:' || transfer.id::text || ':' || p_reason_code || ':' || p_amount_cents::text;
  select * into reversal from private.stripe_transfer_reversals
   where environment = p_environment and idempotency_key = key for update;
  if reversal.id is not null then
    return jsonb_build_object(
      'ok', true, 'existing', true, 'reversal_record_id', reversal.id,
      'provider_transfer_id', transfer.provider_transfer_id,
      'provider_reversal_id', reversal.provider_reversal_id,
      'amount_cents', reversal.amount_cents, 'currency_code', reversal.currency_code,
      'status', reversal.status, 'idempotency_key', reversal.idempotency_key
    );
  end if;
  insert into private.stripe_transfer_reversals(
    environment, transfer_record_id, payment_intent_id, provider_transfer_id,
    amount_cents, currency_code, reason_code, idempotency_key, status
  ) values (
    p_environment, transfer.id, transfer.payment_intent_id, transfer.provider_transfer_id,
    p_amount_cents, transfer.currency_code, p_reason_code, key, 'pending'
  ) returning * into reversal;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names
  ) values (
    p_requested_by, p_environment, 'transfer_reversal_prepared', 'transfer', transfer.id,
    p_reason_code, array['amount_cents', 'provider_transfer_id']
  );
  return jsonb_build_object(
    'ok', true, 'existing', false, 'reversal_record_id', reversal.id,
    'provider_transfer_id', transfer.provider_transfer_id,
    'amount_cents', reversal.amount_cents, 'currency_code', reversal.currency_code,
    'status', reversal.status, 'idempotency_key', reversal.idempotency_key
  );
end;
$$;

create or replace function public.stripe_server_record_transfer_reversal_v1(
  p_reversal_record_id uuid,
  p_provider_reversal_id text,
  p_status text,
  p_unrecovered_cents integer default 0,
  p_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  reversal private.stripe_transfer_reversals%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  next_reversed integer;
begin
  perform private.require_stripe_service_role();
  select * into reversal from private.stripe_transfer_reversals where id = p_reversal_record_id for update;
  if reversal.id is null then raise exception 'transfer_reversal_not_found'; end if;
  if reversal.status = 'succeeded' and reversal.provider_reversal_id is not distinct from p_provider_reversal_id then
    return jsonb_build_object('ok', true, 'idempotent', true, 'reversal_record_id', reversal.id, 'status', reversal.status);
  end if;
  if p_status not in ('succeeded', 'failed', 'needs_review') then
    raise exception 'invalid_reversal_status';
  end if;
  if p_status = 'succeeded' and (p_provider_reversal_id is null or p_provider_reversal_id !~ '^trr_[A-Za-z0-9]+$') then
    raise exception 'provider_reversal_reference_required';
  end if;
  update private.stripe_transfer_reversals
     set provider_reversal_id = coalesce(p_provider_reversal_id, provider_reversal_id),
         status = p_status,
         unrecovered_cents = greatest(coalesce(p_unrecovered_cents, 0), 0),
         failure_code = p_failure_code,
         updated_at = now()
   where id = reversal.id
   returning * into reversal;
  if p_status = 'succeeded' then
    select * into transfer from private.stripe_job_transfers where id = reversal.transfer_record_id for update;
    next_reversed := coalesce(transfer.amount_reversed_cents, 0) + reversal.amount_cents;
    update private.stripe_job_transfers
       set amount_reversed_cents = next_reversed,
           status = case when next_reversed >= amount_cents then 'reversed' else 'partially_reversed' end,
           reversed_at = coalesce(reversed_at, now()),
           updated_at = now()
     where id = transfer.id;
  end if;
  if coalesce(p_unrecovered_cents, 0) > 0 then
    insert into private.stripe_negative_balance_reviews(
      environment, payment_intent_id, reversal_id, unrecovered_cents, currency_code, safe_reason_code
    ) values (
      reversal.environment, reversal.payment_intent_id, reversal.id, p_unrecovered_cents,
      reversal.currency_code, 'unrecovered_transfer_reversal'
    );
    insert into private.stripe_financial_incidents(
      request_id, environment, category, severity, subject_type, subject_id,
      amount_cents, currency_code, safe_code, payload_sha256, status
    ) values (
      reversal.id, reversal.environment, 'negative_balance', 'high', 'transfer',
      reversal.transfer_record_id, p_unrecovered_cents, reversal.currency_code,
      'unrecovered_transfer_reversal', encode(sha256(convert_to(reversal.id::text, 'utf8')), 'hex'), 'open'
    ) on conflict (environment, request_id) do nothing;
  end if;
  insert into private.stripe_financial_audit_events(
    environment, event_type, subject_type, subject_id, safe_reason_code, field_names
  ) values (
    reversal.environment, 'transfer_reversal_recorded', 'transfer_reversal', reversal.id,
    p_status, array['status', 'unrecovered_cents', 'provider_reversal_id']
  );
  return jsonb_build_object(
    'ok', true, 'reversal_record_id', reversal.id, 'status', reversal.status,
    'unrecovered_cents', reversal.unrecovered_cents
  );
end;
$$;

create or replace function public.stripe_server_freeze_age18_guardian_mapping_v1(
  p_teen_user_id uuid,
  p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  transition private.stripe_age18_transitions%rowtype;
begin
  perform private.require_stripe_service_role();
  if p_environment not in ('test', 'live') then raise exception 'stripe_environment_mismatch'; end if;
  select * into teen from public.profiles where id = p_teen_user_id;
  if teen.id is null then raise exception 'teen_profile_required'; end if;
  if teen.date_of_birth is null or teen.date_of_birth > (current_date - interval '18 years')::date then
    return jsonb_build_object('ok', true, 'frozen', false, 'reason', 'teen_still_under_18');
  end if;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = p_teen_user_id and environment = p_environment and status = 'active'
   for update;
  if mapping.id is not null then
    update private.stripe_guardian_recipient_mappings
       set status = 'review_required', updated_at = now()
     where id = mapping.id;
    update private.stripe_guardian_payment_authorizations
       set status = 'review_required', updated_at = now()
     where id = mapping.authorization_id and status = 'active';
  end if;
  insert into private.stripe_age18_transitions(
    teen_user_id, environment, mapping_id, authorization_id, status
  ) values (
    p_teen_user_id, p_environment, mapping.id, mapping.authorization_id, 'adult_account_required'
  )
  on conflict (teen_user_id, environment) do update
    set status = 'adult_account_required', mapping_id = excluded.mapping_id
  returning * into transition;
  insert into private.stripe_financial_audit_events(
    environment, event_type, subject_type, subject_id, safe_reason_code, field_names
  ) values (
    p_environment, 'age18_guardian_mapping_frozen', 'teen', p_teen_user_id,
    'adult_account_transition_required', array['status', 'frozen_at']
  );
  return jsonb_build_object(
    'ok', true, 'frozen', true, 'transition_id', transition.id,
    'status', transition.status, 'requires_adult_account', true
  );
end;
$$;

create or replace function public.stripe_server_record_account_deauthorized_v1(
  p_environment text,
  p_provider_account_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  update private.stripe_connected_accounts
     set onboarding_status = 'disconnected',
         payouts_enabled = false,
         transfers_capability_status = 'inactive',
         requirements_status = 'restricted',
         disconnected_at = coalesce(disconnected_at, now()),
         updated_at = now()
   where environment = p_environment and provider_account_id = p_provider_account_id
   returning * into account;
  if account.id is null then
    return jsonb_build_object('ok', true, 'ignored', true, 'code', 'connected_account_not_owned_by_mort');
  end if;
  update private.stripe_guardian_recipient_mappings
     set status = 'review_required', updated_at = now()
   where connected_account_id = account.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    environment, event_type, subject_type, subject_id, safe_reason_code, field_names
  ) values (
    p_environment, 'connected_account_deauthorized', 'connected_account', account.id,
    'account_application_deauthorized', array['onboarding_status', 'transfers_capability_status']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id, 'status', 'disconnected');
end;
$$;

create or replace function public.stripe_server_claim_reconciliation_v1(
  p_request_id uuid, p_environment text, p_scope text,
  p_subject_reference uuid default null, p_lease_seconds integer default 120
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_run private.stripe_reconciliation_runs%rowtype;
  v_token uuid;
  v_now timestamptz := clock_timestamp();
begin
  perform private.require_stripe_service_role();
  if p_request_id is null or p_environment not in ('test','live')
     or p_scope not in ('payment','connected_account','payout','stale_records','ledger')
     or p_lease_seconds not between 30 and 900 then
    raise exception 'reconciliation_claim_invalid';
  end if;
  select * into v_run from private.stripe_reconciliation_runs
   where environment=p_environment and request_id=p_request_id for update;
  if v_run.id is not null then
    if v_run.scope <> p_scope or v_run.subject_reference is distinct from p_subject_reference then
      raise exception 'reconciliation_request_conflict';
    end if;
    if v_run.status <> 'started' then
      return jsonb_build_object('ok',true,'claimed',false,'terminal',true,
        'run_id',v_run.id,'status',v_run.status,'attempt_count',v_run.attempt_count);
    end if;
    if v_run.processing_lease_token is not null and v_run.processing_lease_until > v_now then
      return jsonb_build_object('ok',true,'claimed',false,'terminal',false,
        'run_id',v_run.id,'status',v_run.status,'attempt_count',v_run.attempt_count);
    end if;
    v_token := gen_random_uuid();
    update private.stripe_reconciliation_runs
       set processing_lease_token=v_token,
           processing_lease_until=v_now+make_interval(secs=>p_lease_seconds),
           attempt_count=attempt_count+1,
           updated_at=v_now
     where id=v_run.id returning * into v_run;
  else
    v_token := gen_random_uuid();
    insert into private.stripe_reconciliation_runs(
      environment,scope,subject_reference,status,request_id,
      processing_lease_token,processing_lease_until,attempt_count,started_at,updated_at
    ) values (
      p_environment,p_scope,p_subject_reference,'started',p_request_id,
      v_token,v_now+make_interval(secs=>p_lease_seconds),1,v_now,v_now
    ) returning * into v_run;
  end if;
  insert into private.stripe_financial_audit_events(
    environment,event_type,subject_type,subject_id,safe_reason_code,field_names
  ) values (
    p_environment,'reconciliation_lease_claimed','reconciliation',v_run.id,
    case when v_run.attempt_count>1 then 'stale_lease_reclaimed' else 'lease_claimed' end,
    array['scope','attempt_count','processing_lease_until']
  );
  return jsonb_build_object('ok',true,'claimed',true,'terminal',false,
    'run_id',v_run.id,'lease_token',v_token,'lease_until',v_run.processing_lease_until,
    'attempt_count',v_run.attempt_count);
end;
$$;

create or replace function public.stripe_server_complete_reconciliation_v1(
  p_run_id uuid, p_lease_token uuid, p_status text, p_safe_result_code text,
  p_discrepancy_count integer default 0, p_stuck_lease_count integer default 0
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_run private.stripe_reconciliation_runs%rowtype;
  v_now timestamptz := clock_timestamp();
begin
  perform private.require_stripe_service_role();
  if p_run_id is null or p_lease_token is null
     or p_status not in ('matched','corrected','needs_review','failed')
     or p_safe_result_code is null or p_safe_result_code !~ '^[a-z][a-z0-9_]{2,63}$' then
    raise exception 'reconciliation_completion_invalid';
  end if;
  select * into v_run from private.stripe_reconciliation_runs where id=p_run_id for update;
  if v_run.id is null then raise exception 'reconciliation_run_not_found'; end if;
  if v_run.status <> 'started' then
    return jsonb_build_object('ok',true,'idempotent',true,'run_id',v_run.id,'status',v_run.status);
  end if;
  if v_run.processing_lease_token is distinct from p_lease_token
     or v_run.processing_lease_until is null or v_run.processing_lease_until <= v_now then
    raise exception 'reconciliation_lease_invalid';
  end if;
  update private.stripe_reconciliation_runs
     set status=p_status,safe_result_code=p_safe_result_code,completed_at=v_now,
         processing_lease_token=null,processing_lease_until=null,updated_at=v_now,
         discrepancy_count=greatest(coalesce(p_discrepancy_count,0),0),
         stuck_lease_count=greatest(coalesce(p_stuck_lease_count,0),0)
   where id=p_run_id returning * into v_run;
  insert into private.stripe_financial_audit_events(
    environment,event_type,subject_type,subject_id,safe_reason_code,field_names
  ) values (
    v_run.environment,'reconciliation_completed','reconciliation',v_run.id,
    p_safe_result_code,array['scope','status','attempt_count','completed_at']
  );
  return jsonb_build_object('ok',true,'idempotent',false,'run_id',v_run.id,
    'status',v_run.status,'attempt_count',v_run.attempt_count,
    'discrepancy_count', v_run.discrepancy_count, 'stuck_lease_count', v_run.stuck_lease_count);
end;
$$;

create or replace function public.stripe_server_detect_stuck_webhook_leases_v1(
  p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stuck integer;
begin
  perform private.require_stripe_service_role();
  select count(*) into stuck
    from private.stripe_webhook_events
   where environment = p_environment
     and processing_status in ('received', 'processing')
     and processing_lease_until is not null
     and processing_lease_until <= clock_timestamp();
  return jsonb_build_object('ok', true, 'stuck_lease_count', stuck);
end;
$$;

create or replace function public.stripe_server_list_ledger_snapshot_v1(
  p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  return jsonb_build_object(
    'ok', true,
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'provider_payment_intent_id', provider_payment_intent_id,
        'status', status, 'amount_cents', total_amount_cents, 'currency_code', currency_code
      )) from private.stripe_job_payment_intents where environment = p_environment
    ), '[]'::jsonb),
    'transfers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'provider_transfer_id', provider_transfer_id,
        'status', status, 'amount_cents', amount_cents,
        'amount_reversed_cents', amount_reversed_cents
      )) from private.stripe_job_transfers where environment = p_environment
    ), '[]'::jsonb),
    'reversals', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'provider_reversal_id', provider_reversal_id,
        'status', status, 'amount_cents', amount_cents
      )) from private.stripe_transfer_reversals where environment = p_environment
    ), '[]'::jsonb),
    'refunds', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'provider_refund_id', provider_refund_id,
        'status', status, 'amount_cents', amount_cents
      )) from private.stripe_job_refunds where environment = p_environment
    ), '[]'::jsonb),
    'disputes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'provider_dispute_id', provider_dispute_id,
        'status', status, 'amount_cents', amount_cents
      )) from private.stripe_job_disputes where environment = p_environment
    ), '[]'::jsonb),
    'payouts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'provider_payout_id', provider_payout_id,
        'status', status, 'amount_cents', amount_cents
      )) from private.stripe_payout_events where environment = p_environment
    ), '[]'::jsonb)
  );
end;
$$;

-- Keep the teen resolver fail-closed after an 18th-birthday freeze.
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
  if exists (
    select 1 from private.stripe_age18_transitions
     where teen_user_id = p_teen_user_id and environment = p_environment
       and status in ('frozen', 'adult_account_required')
  ) then
    return account;
  end if;
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations payment_auth
      on payment_auth.id = mapping.authorization_id
     and payment_auth.status = 'active'
     and payment_auth.revoked_at is null
    join public.guardian_links link
      on link.id = payment_auth.guardian_link_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status::text in ('verified', 'approved')
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and connected.onboarding_status not in ('restricted', 'disconnected')
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;

revoke all on function public.stripe_server_prepare_transfer_reversal_v1(text,text,integer,text,uuid) from public, anon, authenticated;
revoke all on function public.stripe_server_record_transfer_reversal_v1(uuid,text,text,integer,text) from public, anon, authenticated;
revoke all on function public.stripe_server_freeze_age18_guardian_mapping_v1(uuid,text) from public, anon, authenticated;
revoke all on function public.stripe_server_record_account_deauthorized_v1(text,text) from public, anon, authenticated;
revoke all on function public.stripe_server_claim_reconciliation_v1(uuid,text,text,uuid,integer) from public, anon, authenticated;
revoke all on function public.stripe_server_complete_reconciliation_v1(uuid,uuid,text,text,integer,integer) from public, anon, authenticated;
revoke all on function public.stripe_server_detect_stuck_webhook_leases_v1(text) from public, anon, authenticated;
revoke all on function public.stripe_server_list_ledger_snapshot_v1(text) from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer_reversal_v1(text,text,integer,text,uuid) to service_role;
grant execute on function public.stripe_server_record_transfer_reversal_v1(uuid,text,text,integer,text) to service_role;
grant execute on function public.stripe_server_freeze_age18_guardian_mapping_v1(uuid,text) to service_role;
grant execute on function public.stripe_server_record_account_deauthorized_v1(text,text) to service_role;
grant execute on function public.stripe_server_claim_reconciliation_v1(uuid,text,text,uuid,integer) to service_role;
grant execute on function public.stripe_server_complete_reconciliation_v1(uuid,uuid,text,text,integer,integer) to service_role;
grant execute on function public.stripe_server_detect_stuck_webhook_leases_v1(text) to service_role;
grant execute on function public.stripe_server_list_ledger_snapshot_v1(text) to service_role;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;
