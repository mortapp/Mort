-- Production-baseline webhook observation claim/finish RPCs.
-- Self-contained: production does not have the generic-chain v2 claim helper.
-- Does not enable Stripe runtime controls.

alter table private.stripe_webhook_events
  add column if not exists observation_resource_key text,
  add column if not exists processing_lease_token uuid,
  add column if not exists processing_lease_until timestamptz;

create table if not exists private.stripe_webhook_observations (
  environment text not null check (environment in ('test', 'live')),
  resource_key text not null,
  state_sha256 text not null check (state_sha256 ~ '^[a-f0-9]{64}$'),
  last_applied_at timestamptz not null default now(),
  primary key (environment, resource_key)
);
alter table private.stripe_webhook_observations enable row level security;
alter table private.stripe_webhook_observations force row level security;
revoke all on private.stripe_webhook_observations from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_webhook_observations to service_role;

create or replace function public.stripe_server_claim_webhook_event_v3(
  p_environment text, p_provider_event_id text, p_event_type text,
  p_provider_created_at timestamptz, p_payload_sha256 text, p_resource_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event private.stripe_webhook_events%rowtype;
  v_token uuid;
  v_now timestamptz := clock_timestamp();
begin
  perform private.require_stripe_service_role();
  if p_environment is null or p_environment not in ('test', 'live') or p_resource_key is null
     or length(p_resource_key) > 220
     or p_resource_key !~ '^(payment|account|transfer|dispute|refund|charge|payout):(platform|acct_[A-Za-z0-9]+):[a-z]+_[A-Za-z0-9]+$'
  then raise exception 'invalid_webhook_resource'; end if;
  if p_environment is distinct from (
    select private.stripe_environment_for_mode(mode)
    from private.stripe_runtime_controls where singleton
  ) then raise exception 'stripe_environment_mismatch'; end if;
  if p_provider_event_id is null or p_provider_event_id !~ '^evt_[A-Za-z0-9]+$'
     or p_payload_sha256 is null or p_payload_sha256 !~ '^[a-f0-9]{64}$' then
    raise exception 'stripe_webhook_envelope_invalid';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('stripe_webhook:' || p_environment || ':' || p_resource_key, 0));

  select * into v_event from private.stripe_webhook_events
   where environment = p_environment and provider_event_id = p_provider_event_id
   for update;
  if v_event.id is not null then
    if v_event.payload_sha256 is distinct from p_payload_sha256 then
      raise exception 'stripe_webhook_replay_payload_mismatch';
    end if;
    if v_event.processing_status in ('processed', 'ignored') then
      return jsonb_build_object('ok', true, 'claimed', false, 'processing_status', v_event.processing_status);
    end if;
    if v_event.processing_lease_token is not null
       and coalesce(v_event.processing_lease_until, v_event.lease_expires_at) > v_now then
      return jsonb_build_object('ok', true, 'claimed', false, 'processing_status', v_event.processing_status);
    end if;
    v_token := gen_random_uuid();
    update private.stripe_webhook_events
       set processing_status = 'received',
           processing_lease_token = v_token,
           lease_token = v_token,
           processing_lease_until = v_now + interval '120 seconds',
           lease_expires_at = v_now + interval '120 seconds',
           observation_resource_key = p_resource_key,
           attempt_count = attempt_count + 1
     where id = v_event.id;
    return jsonb_build_object('ok', true, 'claimed', true, 'lease_token', v_token, 'processing_status', 'received');
  end if;

  v_token := gen_random_uuid();
  insert into private.stripe_webhook_events(
    environment, provider_event_id, event_type, provider_created_at, payload_sha256,
    signature_verified, processing_status, observation_resource_key,
    processing_lease_token, lease_token, processing_lease_until, lease_expires_at, attempt_count
  ) values (
    p_environment, p_provider_event_id, p_event_type, p_provider_created_at, p_payload_sha256,
    true, 'received', p_resource_key, v_token, v_token,
    v_now + interval '120 seconds', v_now + interval '120 seconds', 1
  );
  return jsonb_build_object('ok', true, 'claimed', true, 'lease_token', v_token, 'processing_status', 'received');
end;
$$;

create or replace function public.stripe_server_finish_webhook_observation_v3(
  p_environment text, p_provider_event_id text, p_lease_token uuid, p_observation jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event private.stripe_webhook_events%rowtype;
  v_status text := 'processed';
  v_code text := 'stripe_provider_state_synchronized';
begin
  perform private.require_stripe_service_role();
  select * into v_event from private.stripe_webhook_events
   where environment = p_environment and provider_event_id = p_provider_event_id for update;
  if v_event.id is null or p_lease_token is null
     or v_event.processing_lease_token is distinct from p_lease_token then
    raise exception 'stripe_webhook_claim_no_longer_active';
  end if;
  if p_observation is null then
    v_status := 'failed';
    v_code := 'webhook_processing_retry_required';
  elsif p_observation->>'kind' in ('ignored', 'recorded') then
    v_status := case when p_observation->>'kind' = 'ignored' then 'ignored' else 'processed' end;
    v_code := coalesce(p_observation->>'code', 'stripe_provider_state_synchronized');
  end if;
  update private.stripe_webhook_events
     set processing_status = v_status,
         safe_failure_code = v_code,
         processed_at = clock_timestamp(),
         processing_lease_token = null,
         processing_lease_until = null
   where id = v_event.id;
  return jsonb_build_object('ok', true, 'processing_status', v_status, 'code', v_code);
end;
$$;

revoke all on function public.stripe_server_claim_webhook_event_v3(text, text, text, timestamptz, text, text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_finish_webhook_observation_v3(text, text, uuid, jsonb)
  from public, anon, authenticated;
grant execute on function public.stripe_server_claim_webhook_event_v3(text, text, text, timestamptz, text, text) to service_role;
grant execute on function public.stripe_server_finish_webhook_observation_v3(text, text, uuid, jsonb) to service_role;
