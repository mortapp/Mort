-- Pass 2 production-baseline contract repairs.
-- Pending explicit production approval. Do not apply from this branch.
-- Non-destructive. Live Stripe flags stay unchanged. The reconciliation
-- schedule is installed disabled and cannot invoke the worker until an
-- operator enables the gate and stores the operations secret.

-- Staff dispute review needs the production payment-dispute contract that
-- mort-web already calls. Earlier pending SQL created stub tables only.
alter table public.job_payment_obligations
  add column if not exists satisfied_at timestamptz;

alter table public.payment_disputes
  add column if not exists obligation_id uuid,
  add column if not exists opened_by uuid,
  add column if not exists worker_id uuid,
  add column if not exists poster_id uuid,
  add column if not exists closed_at timestamptz,
  add column if not exists updated_at timestamptz not null default now();

alter table public.payment_dispute_decisions
  add column if not exists dispute_id uuid,
  add column if not exists reviewer_id uuid,
  add column if not exists decision_type text,
  add column if not exists rationale text,
  add column if not exists recommended_amount_cents integer,
  add column if not exists is_court_judgment boolean not null default false,
  add column if not exists is_criminal_finding boolean not null default false,
  add column if not exists appeal_available boolean not null default true,
  add column if not exists decided_at timestamptz not null default now(),
  add column if not exists created_at timestamptz not null default now();

alter table public.payment_dispute_timeline
  add column if not exists dispute_id uuid,
  add column if not exists actor_id uuid,
  add column if not exists event_type text,
  add column if not exists event_summary text,
  add column if not exists created_at timestamptz not null default now();

create table if not exists public.payment_dispute_assignments (
  id uuid primary key default gen_random_uuid(),
  dispute_id uuid not null references public.payment_disputes(id) on delete restrict,
  reviewer_id uuid not null references public.profiles(id) on delete restrict,
  assigned_by uuid not null references public.profiles(id) on delete restrict,
  purpose text not null,
  status text not null default 'active',
  assigned_at timestamptz not null default now(),
  expires_at timestamptz not null,
  completed_at timestamptz
);

create table if not exists public.poster_payment_restrictions (
  id uuid primary key default gen_random_uuid(),
  poster_id uuid not null references public.profiles(id) on delete restrict,
  dispute_id uuid not null references public.payment_disputes(id) on delete restrict,
  restriction_type text not null,
  status text not null default 'active',
  private_reason text not null,
  imposed_by uuid not null references public.profiles(id) on delete restrict,
  imposed_at timestamptz not null default now(),
  expires_at timestamptz
);

alter table public.payment_disputes enable row level security;
alter table public.payment_dispute_decisions enable row level security;
alter table public.payment_dispute_timeline enable row level security;
alter table public.payment_dispute_assignments enable row level security;
alter table public.poster_payment_restrictions enable row level security;
revoke all on public.payment_dispute_decisions, public.payment_dispute_assignments, public.poster_payment_restrictions
  from public, anon, authenticated;

create or replace function private.is_assigned_payment_dispute_reviewer(
  p_dispute_id uuid,
  p_user_id uuid default auth.uid()
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_dispute_id is not null
    and p_user_id is not null
    and exists (
      select 1
      from public.payment_dispute_assignments assignment
      where assignment.dispute_id = p_dispute_id
        and assignment.reviewer_id = p_user_id
        and assignment.status = 'active'
        and assignment.expires_at > now()
    );
$$;
revoke all on function private.is_assigned_payment_dispute_reviewer(uuid, uuid)
  from public, anon, authenticated;

create or replace function public.review_payment_dispute(
  p_dispute_id uuid,
  p_decision_type text,
  p_rationale text,
  p_recommended_amount_cents integer default null,
  p_restrict_poster boolean default false,
  p_restriction_type text default 'block_new_job_publication',
  p_restriction_expires_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_dispute public.payment_disputes%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_decision public.payment_dispute_decisions%rowtype;
  v_status text;
  v_staff boolean;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;

  v_staff := private.has_staff_role(array['admin', 'moderator']::public.mort_role[]);
  if not v_staff and not private.is_assigned_payment_dispute_reviewer(p_dispute_id, auth.uid()) then
    return jsonb_build_object('ok', false, 'code', 'assigned_ready_reviewer_required');
  end if;

  select * into v_dispute
  from public.payment_disputes
  where id = p_dispute_id
  for update;
  if v_dispute.id is null then
    return jsonb_build_object('ok', false, 'code', 'payment_dispute_not_found');
  end if;

  select * into v_obligation
  from public.job_payment_obligations
  where id = v_dispute.obligation_id;
  if v_obligation.id is null then
    return jsonb_build_object('ok', false, 'code', 'payment_obligation_not_found');
  end if;
  if p_decision_type not in (
    'recommend_payment',
    'recommend_partial_payment',
    'request_more_evidence',
    'no_platform_determination',
    'confirm_payment_received'
  ) then
    return jsonb_build_object('ok', false, 'code', 'unsupported_platform_decision');
  end if;
  if char_length(btrim(coalesce(p_rationale, ''))) < 20 then
    return jsonb_build_object('ok', false, 'code', 'substantive_rationale_required');
  end if;
  if p_recommended_amount_cents is not null
     and (p_recommended_amount_cents < 0 or p_recommended_amount_cents > coalesce(v_obligation.amount_cents, 0)) then
    return jsonb_build_object('ok', false, 'code', 'invalid_recommended_amount');
  end if;
  if coalesce(p_restrict_poster, false)
     and p_decision_type = 'no_platform_determination' then
    return jsonb_build_object('ok', false, 'code', 'restriction_requires_preliminary_evidence_basis');
  end if;
  if coalesce(p_restrict_poster, false)
     and p_restriction_type not in (
       'block_new_job_publication',
       'block_new_application_acceptance',
       'pause_repeat_worker_invites'
     ) then
    return jsonb_build_object('ok', false, 'code', 'unsupported_restriction_type');
  end if;
  if coalesce(p_restrict_poster, false)
     and (
       p_restriction_expires_at is null
       or p_restriction_expires_at <= now()
       or p_restriction_expires_at > now() + interval '30 days'
     ) then
    return jsonb_build_object('ok', false, 'code', 'bounded_restriction_expiry_required');
  end if;

  insert into public.payment_dispute_decisions (
    dispute_id, reviewer_id, decision_type, rationale, recommended_amount_cents
  ) values (
    v_dispute.id, auth.uid(), p_decision_type, left(btrim(p_rationale), 4000), p_recommended_amount_cents
  )
  returning * into v_decision;

  v_status := case p_decision_type
    when 'recommend_payment' then 'resolved_payment_recommended'
    when 'recommend_partial_payment' then 'resolved_partial_payment_recommended'
    when 'request_more_evidence' then 'resolved_more_evidence'
    when 'confirm_payment_received' then 'closed_confirmed_paid'
    else 'resolved_no_platform_determination'
  end;

  update public.payment_disputes
     set status = v_status,
         closed_at = case when p_decision_type = 'request_more_evidence' then null else now() end,
         updated_at = now()
   where id = v_dispute.id;

  if p_decision_type = 'confirm_payment_received' then
    update public.job_payment_obligations
       set status = 'worker_confirmed_received',
           satisfied_at = now()
     where id = v_obligation.id;
  end if;

  if coalesce(p_restrict_poster, false) then
    insert into public.poster_payment_restrictions (
      poster_id, dispute_id, restriction_type, private_reason, imposed_by, expires_at
    ) values (
      v_dispute.poster_id,
      v_dispute.id,
      p_restriction_type,
      'Temporary private restriction based on assigned reviewer preliminary evidence assessment; appeal available.',
      auth.uid(),
      p_restriction_expires_at
    );
  end if;

  insert into public.payment_dispute_timeline (
    dispute_id, actor_id, event_type, event_summary
  ) values (
    v_dispute.id,
    auth.uid(),
    'platform_review_decision',
    'Assigned reviewer recorded a private platform recommendation. This is not a court judgment or criminal finding.'
  );

  return jsonb_build_object(
    'ok', true,
    'decision_id', v_decision.id,
    'status', v_status,
    'court_judgment', false,
    'criminal_finding', false,
    'appeal_available', true
  );
end;
$$;
revoke all on function public.review_payment_dispute(uuid, text, text, integer, boolean, text, timestamptz)
  from public, anon;
grant execute on function public.review_payment_dispute(uuid, text, text, integer, boolean, text, timestamptz)
  to authenticated, service_role;

-- Teen payout visibility must resolve the guardian-owned connected account.
-- The previous production function only looked up accounts owned by auth.uid().
create or replace function public.get_my_stripe_payout_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  controls private.stripe_runtime_controls%rowtype;
  connected private.stripe_connected_accounts%rowtype;
  stripe_environment text;
  caller_role text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  select * into strict controls from private.stripe_runtime_controls where singleton;
  stripe_environment := case controls.mode when 'sandbox' then 'test' when 'live' then 'live' else null end;
  select profile.role::text into caller_role from public.profiles profile where profile.id = auth.uid();

  if stripe_environment is not null then
    select * into connected
      from private.stripe_connected_accounts
     where user_id = auth.uid()
       and environment = stripe_environment;

    if connected.id is null and caller_role = 'teen' then
      select connected_account.* into connected
        from private.stripe_guardian_recipient_mappings mapping
        join private.stripe_connected_accounts connected_account
          on connected_account.id = mapping.connected_account_id
         and connected_account.user_id = mapping.guardian_user_id
         and connected_account.environment = mapping.environment
        join private.stripe_guardian_payment_authorizations payment_auth
          on payment_auth.id = mapping.authorization_id
         and payment_auth.teen_user_id = mapping.teen_user_id
         and payment_auth.guardian_user_id = mapping.guardian_user_id
         and payment_auth.environment = mapping.environment
         and payment_auth.status = 'active'
         and payment_auth.revoked_at is null
       where mapping.teen_user_id = auth.uid()
         and mapping.environment = stripe_environment
         and mapping.status = 'active'
         and mapping.revoked_at is null
       limit 1;
    end if;
  end if;

  return jsonb_build_object(
    'configured', false,
    'enabled', controls.connected_onboarding_enabled and controls.payouts_approved,
    'connected', connected.id is not null,
    'onboarding_status', coalesce(connected.onboarding_status, 'not_started'),
    'details_submitted', coalesce(connected.details_submitted, false),
    'payouts_enabled', coalesce(connected.payouts_enabled, false),
    'transfers_capability_status', coalesce(connected.transfers_capability_status, 'inactive'),
    'requirements_status', coalesce(connected.requirements_status, 'unknown'),
    'account_owner', case
      when connected.id is null then null
      when connected.user_id = auth.uid() then 'self'
      else 'guardian'
    end
  );
end;
$$;

create table if not exists private.stripe_reconciliation_schedule (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false,
  function_url text,
  updated_at timestamptz not null default now(),
  constraint stripe_reconciliation_schedule_url_check
    check (function_url is null or function_url ~ '^https://[a-z0-9.-]+/functions/v1/stripe-reconcile-ledger$')
);
insert into private.stripe_reconciliation_schedule(singleton, enabled)
values (true, false)
on conflict (singleton) do nothing;
alter table private.stripe_reconciliation_schedule enable row level security;
alter table private.stripe_reconciliation_schedule force row level security;
revoke all on private.stripe_reconciliation_schedule from public, anon, authenticated;
grant select, insert, update on private.stripe_reconciliation_schedule to service_role;

create or replace function public.stripe_server_recover_stuck_webhook_leases_v1(
  p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  recovered integer := 0;
begin
  perform private.require_stripe_service_role();
  if p_environment is null or p_environment not in ('test', 'live') then
    raise exception 'invalid_stripe_environment';
  end if;

  update private.stripe_webhook_events
     set processing_status = 'failed',
         safe_failure_code = 'stuck_lease_recovered',
         processed_at = clock_timestamp(),
         processing_lease_token = null,
         processing_lease_until = null,
         lease_token = null,
         lease_expires_at = null
   where environment = p_environment
     and processing_status in ('received', 'processing')
     and coalesce(processing_lease_until, lease_expires_at) is not null
     and coalesce(processing_lease_until, lease_expires_at) <= clock_timestamp();
  get diagnostics recovered = row_count;

  if recovered > 0 and to_regclass('private.stripe_financial_audit_events') is not null then
    insert into private.stripe_financial_audit_events(
      environment, event_type, subject_type, subject_id, field_names
    ) values (
      p_environment, 'stuck_webhook_leases_recovered', 'stripe_webhook_events',
      gen_random_uuid(), array['processing_status', 'safe_failure_code']
    );
  end if;

  return jsonb_build_object('ok', true, 'recovered_count', recovered);
end;
$$;
revoke all on function public.stripe_server_recover_stuck_webhook_leases_v1(text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_recover_stuck_webhook_leases_v1(text)
  to service_role;

create or replace function private.stripe_reconciliation_schedule_tick()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  schedule private.stripe_reconciliation_schedule%rowtype;
  secret text;
  environment text;
  recovered jsonb;
begin
  select * into schedule from private.stripe_reconciliation_schedule where singleton;
  if schedule.enabled is not true then
    return jsonb_build_object('ok', true, 'scheduled', false, 'code', 'reconciliation_schedule_disabled');
  end if;

  select private.stripe_environment_for_mode(mode) into environment
    from private.stripe_runtime_controls where singleton;
  if environment is not null then
    recovered := public.stripe_server_recover_stuck_webhook_leases_v1(environment);
  end if;

  if schedule.function_url is null then
    return jsonb_build_object('ok', false, 'scheduled', true, 'code', 'reconciliation_function_url_missing', 'recovery', recovered);
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    return jsonb_build_object('ok', false, 'scheduled', true, 'code', 'reconciliation_vault_unavailable', 'recovery', recovered);
  end if;

  select decrypted_secret into secret
    from vault.decrypted_secrets
   where name = 'stripe_reconcile_operations_secret'
   limit 1;
  if secret is null or length(secret) < 32 then
    return jsonb_build_object('ok', false, 'scheduled', true, 'code', 'reconciliation_operations_secret_missing', 'recovery', recovered);
  end if;
  if not exists (select 1 from pg_extension where extname = 'pg_net') then
    return jsonb_build_object('ok', false, 'scheduled', true, 'code', 'reconciliation_pg_net_unavailable', 'recovery', recovered);
  end if;

  perform net.http_post(
    url := schedule.function_url,
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-mort-operations-secret', secret
    ),
    body := '{}'::jsonb
  );
  return jsonb_build_object('ok', true, 'scheduled', true, 'code', 'reconciliation_invoked', 'recovery', recovered);
end;
$$;
revoke all on function private.stripe_reconciliation_schedule_tick()
  from public, anon, authenticated;

do $schedule$
declare
  existing_job bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    for existing_job in
      select jobid from cron.job where jobname = 'mort-stripe-reconcile-ledger'
    loop
      perform cron.unschedule(existing_job);
    end loop;
    perform cron.schedule(
      'mort-stripe-reconcile-ledger',
      '*/15 * * * *',
      $cron$select private.stripe_reconciliation_schedule_tick();$cron$
    );
  end if;
end
$schedule$;
