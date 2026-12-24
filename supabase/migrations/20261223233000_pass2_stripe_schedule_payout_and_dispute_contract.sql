-- Pass 2 generic-chain repairs for guardian-owned payout visibility,
-- stuck webhook lease recovery, and a disabled reconciliation schedule.
-- Live Stripe flags stay unchanged.

create or replace function public.get_my_stripe_payout_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
  payout jsonb;
  caller_role text;
  stripe_environment text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  select * into control from private.stripe_runtime_controls where singleton;
  stripe_environment := private.stripe_environment_for_mode(control.mode);
  select profile.role::text into caller_role from public.profiles profile where profile.id = auth.uid();

  select * into account
    from private.stripe_connected_accounts
   where user_id = auth.uid()
     and environment = stripe_environment;

  if account.id is null
     and caller_role = 'teen'
     and to_regclass('private.stripe_guardian_recipient_mappings') is not null then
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
     where mapping.teen_user_id = auth.uid()
       and mapping.environment = stripe_environment
       and mapping.status = 'active'
       and mapping.revoked_at is null
     limit 1;
  end if;

  if account.id is null then
    return jsonb_build_object(
      'status', 'not_started',
      'onboarding_available', control.stripe_connected_onboarding_enabled,
      'provider', 'stripe'
    );
  end if;

  -- Teens may see guardian-account readiness, never the guardian payout destination.
  if account.user_id = auth.uid() then
    select jsonb_build_object(
      'status', event.status,
      'amount_cents', event.amount_cents,
      'currency_code', event.currency_code,
      'destination_type', event.destination_type,
      'destination_last4', event.destination_last4,
      'arrival_at', event.arrival_at,
      'updated_at', event.updated_at
    ) into payout
    from private.stripe_payout_events event
    where event.connected_account_id = account.id
    order by event.created_at desc
    limit 1;
  end if;

  return jsonb_build_object(
    'status', account.onboarding_status,
    'details_submitted', account.details_submitted,
    'payouts_enabled', account.payouts_enabled,
    'transfers_status', account.transfers_capability_status,
    'requirements_status', account.requirements_status,
    'guardian_requirement_status', account.guardian_requirement_status,
    'disabled_reason_code', account.disabled_reason_code,
    'country', account.country,
    'default_currency', account.default_currency,
    'last_synchronized_at', account.last_synchronized_at,
    'latest_payout', payout,
    'account_owner', case when account.user_id = auth.uid() then 'self' else 'guardian' end,
    'provider', 'stripe'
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
         processing_lease_until = null
   where environment = p_environment
     and processing_status in ('received', 'processing')
     and processing_lease_until is not null
     and processing_lease_until <= clock_timestamp();
  get diagnostics recovered = row_count;

  if recovered > 0 then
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
  control private.stripe_runtime_controls%rowtype;
begin
  select * into schedule from private.stripe_reconciliation_schedule where singleton;
  if schedule.enabled is not true then
    return jsonb_build_object('ok', true, 'scheduled', false, 'code', 'reconciliation_schedule_disabled');
  end if;

  select * into control from private.stripe_runtime_controls where singleton;
  environment := private.stripe_environment_for_mode(control.mode);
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
