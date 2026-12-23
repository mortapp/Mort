-- Owner decision (2026-11-26): a deletion request suspends the account and ends
-- all sessions immediately, at request time (not at processor claim).
-- Cancelling restores the account to the status it had before the request.
-- Rollback: re-create the two functions from migration
-- account_deletion_request_api_and_processor_state and drop the column.

alter table public.account_deletion_requests
  add column if not exists previous_account_status text;

alter table public.account_deletion_requests
  drop constraint if exists account_deletion_previous_status_check;
alter table public.account_deletion_requests
  add constraint account_deletion_previous_status_check
  check (previous_account_status is null
         or previous_account_status in ('pending', 'active', 'suspended', 'closed'));

create or replace function public.request_account_deletion(p_source text default 'in_app')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source text := lower(btrim(coalesce(p_source, 'in_app')));
  v_issued_at bigint;
  v_prior_status text;
  v_request public.account_deletion_requests%rowtype;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if v_source not in ('in_app', 'web') then
    return jsonb_build_object('ok', false, 'code', 'invalid_request_source');
  end if;

  -- Recent sign-in required: the access token must have been issued <= 10 min ago.
  begin
    v_issued_at := (auth.jwt() ->> 'iat')::bigint;
  exception when others then
    v_issued_at := null;
  end;
  if v_issued_at is null or extract(epoch from now())::bigint - v_issued_at > 600 then
    return jsonb_build_object('ok', false, 'code', 'recent_reauthentication_required');
  end if;

  -- Serialize per user so concurrent calls cannot create two open requests.
  perform pg_advisory_xact_lock(hashtextextended('account_deletion:' || auth.uid()::text, 0));

  select r.* into v_request from public.account_deletion_requests r
  where r.user_id = auth.uid()
    and r.status in ('requested', 'processing', 'retry_pending', 'retention_review')
  order by r.requested_at desc limit 1;
  if v_request.id is not null then
    return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
  end if;

  if (select count(*) from public.account_deletion_requests r
      where r.user_id = auth.uid() and r.requested_at > now() - interval '24 hours') >= 3 then
    return jsonb_build_object('ok', false, 'code', 'account_deletion_rate_limited');
  end if;

  select p.account_status into v_prior_status
  from public.profiles p where p.id = auth.uid() for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'profile_not_found');
  end if;

  insert into public.account_deletion_requests
    (user_id, requester_fingerprint, source, identity_confirmed_at, previous_account_status)
  values
    (auth.uid(), encode(extensions.digest(auth.uid()::text, 'sha256'), 'hex'), v_source, now(), v_prior_status)
  returning * into v_request;

  -- Immediate suspension + sign-out (leaves 'suspended'/'closed' untouched).
  update public.profiles
  set account_status = 'suspended', updated_at = now()
  where id = auth.uid() and account_status in ('pending', 'active');
  delete from auth.refresh_tokens where user_id = auth.uid()::text;
  delete from auth.sessions where user_id = auth.uid();

  return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
end;
$$;

create or replace function public.cancel_account_deletion_request()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request public.account_deletion_requests%rowtype;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  perform pg_advisory_xact_lock(hashtextextended('account_deletion:' || auth.uid()::text, 0));

  -- Cancellable before processing, or while parked for retention review
  -- (retention review happens before any data is removed).
  update public.account_deletion_requests r
  set status = 'cancelled', cancelled_at = now(), processor_lock_id = null
  where r.user_id = auth.uid() and r.status in ('requested', 'retention_review')
  returning r.* into v_request;
  if v_request.id is null then
    return jsonb_build_object('ok', false, 'code', 'deletion_request_not_cancellable');
  end if;

  -- Restore only what this request changed.
  if v_request.previous_account_status in ('pending', 'active') then
    update public.profiles
    set account_status = v_request.previous_account_status, updated_at = now()
    where id = auth.uid() and account_status = 'suspended';
  end if;

  return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
end;
$$;

revoke all on function public.request_account_deletion(text) from public, anon;
revoke all on function public.cancel_account_deletion_request() from public, anon;
grant execute on function public.request_account_deletion(text) to authenticated;
grant execute on function public.cancel_account_deletion_request() to authenticated;
