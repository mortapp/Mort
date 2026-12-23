-- Port of QA 20261122152145 (lease identity + receipts) and 20261122153202
-- (unapproved application cascades), merged with owner decisions of 2026-11-26:
--   * request => account suspended + token refresh blocked + other sessions ended immediately
--   * cancel => prior account status restored
--   * admins are alerted and get a queue + restore action (audit logged)
-- No scheduler is created here.

alter table public.account_deletion_requests
  add column if not exists processor_user_id uuid,
  add column if not exists receipt_hash bytea,
  add column if not exists receipt_expires_at timestamptz;

create unique index if not exists account_deletion_receipt_hash_idx
  on public.account_deletion_requests(receipt_hash) where receipt_hash is not null;

-- Ordinary users read through the redacted RPC; staff use the admin RPCs below.
revoke select on public.account_deletion_requests from authenticated;

create or replace function private.mort_deletion_caller_session(p_recent boolean)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from auth.sessions s join auth.users u on u.id = s.user_id
    where s.user_id = auth.uid()
      and s.id::text = (auth.jwt() ->> 'session_id')
      and (s.not_after is null or s.not_after > now())
      and u.email_confirmed_at is not null
      and (
        not exists (select 1 from auth.mfa_factors f where f.user_id = u.id and f.status = 'verified')
        or (s.aal::text = 'aal2' and auth.jwt() ->> 'aal' = 'aal2')
      )
      and (not p_recent or s.created_at between now() - interval '10 minutes' and now())
  );
$$;
revoke all on function private.mort_deletion_caller_session(boolean) from public, anon, authenticated;

-- In-app alert to every active admin. Never includes user identity.
create or replace function private.mort_notify_staff_account_deletion(p_request_id uuid, p_event text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_title text;
  v_body text;
begin
  if p_event = 'requested' then
    v_title := 'Account deletion requested';
    v_body := 'A user requested account deletion and is suspended. Review it in the admin queue.';
  elsif p_event = 'retention_review' then
    v_title := 'Account deletion needs review';
    v_body := 'A deletion request is paused for retention review. The user stays suspended until it is handled.';
  elsif p_event = 'failed' then
    v_title := 'Account deletion failed';
    v_body := 'A deletion request failed after repeated attempts. The user stays suspended until it is handled.';
  else
    return;
  end if;
  insert into public.notifications (user_id, notification_type, title, body, data)
  select p.id, 'staff_account_deletion_review', v_title, v_body,
         jsonb_build_object('request_id', p_request_id, 'event', p_event)
  from public.profiles p
  where p.role = 'admin' and p.account_status = 'active';
end;
$$;
revoke all on function private.mort_notify_staff_account_deletion(uuid, text) from public, anon, authenticated;

create or replace function public.get_my_account_deletion_request()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_request public.account_deletion_requests%rowtype;
begin
  if not private.mort_deletion_caller_session(false) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select r.* into v_request from public.account_deletion_requests r
    where r.user_id = auth.uid() order by r.requested_at desc limit 1;
  return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
end;
$$;

create or replace function public.request_account_deletion(p_source text default 'in_app')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_session text := auth.jwt() ->> 'session_id';
  v_source text := lower(btrim(coalesce(p_source, 'in_app')));
  v_prior_status text;
  v_request public.account_deletion_requests%rowtype;
begin
  -- Session creation time does not change on token refresh, unlike iat.
  if not private.mort_deletion_caller_session(true) then
    return jsonb_build_object('ok', false, 'code', 'recent_reauthentication_required');
  end if;
  if v_source not in ('in_app', 'web') then
    return jsonb_build_object('ok', false, 'code', 'invalid_request_source');
  end if;
  if not exists (select 1 from public.profiles where id = v_user) then
    return jsonb_build_object('ok', false, 'code', 'deletion_profile_unavailable');
  end if;
  perform pg_advisory_xact_lock(hashtextextended('account_deletion:' || v_user::text, 0));

  select r.* into v_request from public.account_deletion_requests r
    where r.user_id = v_user and r.status in ('requested','processing','retry_pending','retention_review')
    order by r.requested_at desc limit 1;
  if v_request.id is not null then
    return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
  end if;

  if (select count(*) from public.account_deletion_requests r where r.user_id = v_user
      and r.requested_at > now() - interval '24 hours') >= 3 then
    return jsonb_build_object('ok', false, 'code', 'account_deletion_rate_limited');
  end if;

  select p.account_status into v_prior_status from public.profiles p where p.id = v_user for update;

  insert into public.account_deletion_requests
    (user_id, requester_fingerprint, source, identity_confirmed_at, previous_account_status)
  values
    (v_user, encode(extensions.digest(v_user::text, 'sha256'), 'hex'), v_source, now(), v_prior_status)
  returning * into v_request;

  -- Immediate suspension (leaves 'suspended'/'closed' untouched) and token revocation.
  -- The caller's own session row is kept briefly so the receipt call can still
  -- authenticate; the processor deletes it at claim time.
  update public.profiles set account_status = 'suspended', updated_at = now()
    where id = v_user and account_status in ('pending', 'active');
  delete from auth.refresh_tokens where user_id = v_user::text;
  delete from auth.sessions where user_id = v_user and id::text <> coalesce(v_session, '');

  begin
    perform private.mort_notify_staff_account_deletion(v_request.id, 'requested');
  exception when others then
    null; -- alerting must never block a deletion request
  end;

  return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
end;
$$;

create or replace function public.cancel_account_deletion_request()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_request public.account_deletion_requests%rowtype;
begin
  if not private.mort_deletion_caller_session(true) then
    return jsonb_build_object('ok', false, 'code', 'recent_reauthentication_required');
  end if;
  perform pg_advisory_xact_lock(hashtextextended('account_deletion:' || auth.uid()::text, 0));

  -- Cancellable before processing, or while parked for retention review
  -- (review happens before any data is removed).
  update public.account_deletion_requests r
    set status = 'cancelled', cancelled_at = now(), processor_lock_id = null
    where r.user_id = auth.uid() and r.status in ('requested', 'retention_review')
    returning r.* into v_request;
  if v_request.id is null then
    return jsonb_build_object('ok', false, 'code', 'deletion_request_not_cancellable');
  end if;

  if v_request.previous_account_status in ('pending', 'active') then
    update public.profiles set account_status = v_request.previous_account_status, updated_at = now()
      where id = auth.uid() and account_status = 'suspended';
  end if;
  return jsonb_build_object('ok', true, 'request', private.mort_account_deletion_request_json(v_request));
end;
$$;

create or replace function public.issue_my_account_deletion_receipt(p_request_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare v_code text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if not private.mort_deletion_caller_session(true) then return null; end if;
  update public.account_deletion_requests r
    set receipt_hash = extensions.digest(v_code, 'sha256'), receipt_expires_at = now() + interval '90 days'
    where r.id = p_request_id and r.user_id = auth.uid()
      and r.status in ('requested','retry_pending','retention_review','cancelled');
  if not found then return null; end if;
  return v_code;
end;
$$;

create or replace function public.get_account_deletion_receipt_status(p_receipt text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  if p_receipt is null or length(p_receipt) <> 64 or p_receipt !~ '^[0-9a-f]{64}$' then return null; end if;
  select r.status into v_status from public.account_deletion_requests r
    where r.receipt_hash = extensions.digest(p_receipt, 'sha256') and r.receipt_expires_at > now();
  if v_status is null then return null; end if;
  return jsonb_build_object('status', v_status);
end;
$$;
revoke all on function public.issue_my_account_deletion_receipt(uuid) from public, anon, authenticated;
grant execute on function public.issue_my_account_deletion_receipt(uuid) to authenticated;
revoke all on function public.get_account_deletion_receipt_status(text) from public, anon, authenticated;
grant execute on function public.get_account_deletion_receipt_status(text) to anon, authenticated;

create or replace function public.service_assert_account_deletion_lease(p_request_id uuid, p_processor_lock_id uuid)
returns boolean language sql volatile security definer set search_path = '' as $$
  select coalesce(auth.role() = 'service_role', false) and exists (
    select 1 from public.account_deletion_requests r where r.id = p_request_id
      and r.status = 'processing' and r.processor_lock_id = p_processor_lock_id
      and r.processor_user_id is not null
      and r.last_attempt_at > clock_timestamp() - interval '15 minutes'
  );
$$;
revoke all on function public.service_assert_account_deletion_lease(uuid,uuid) from public, anon, authenticated;
grant execute on function public.service_assert_account_deletion_lease(uuid,uuid) to service_role;

create or replace function public.service_claim_account_deletion_request(p_request_id uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_request public.account_deletion_requests%rowtype;
  v_user uuid;
begin
  if auth.role() is distinct from 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'service_role_required');
  end if;
  update public.account_deletion_requests r
    set status = 'failed', processor_lock_id = null, last_error_code = 'deletion_lease_exhausted'
    where (p_request_id is null or r.id = p_request_id) and r.status = 'processing'
      and r.attempt_count >= 5 and coalesce(r.last_attempt_at,r.requested_at) <= now() - interval '15 minutes';
  select r.* into v_request from public.account_deletion_requests r
    where (p_request_id is null or r.id = p_request_id)
      and (
        (r.status = 'requested' and r.requested_at <= now() - interval '5 minutes') or
        (r.status = 'retry_pending' and r.last_attempt_at <= now() - (1 << greatest(r.attempt_count-1,0)) * interval '1 minute') or
        (r.status = 'processing' and coalesce(r.last_attempt_at,r.requested_at) <= now() - interval '15 minutes')
      )
      and r.attempt_count < 5
    order by r.requested_at limit 1 for update skip locked;
  if v_request.id is null then
    return jsonb_build_object('ok', false, 'code', 'deletion_request_unavailable');
  end if;
  v_user := coalesce(v_request.processor_user_id, v_request.user_id);
  if v_user is null then
    update public.account_deletion_requests r set status = 'failed', processor_lock_id = null,
      last_error_code = 'deletion_target_unconfirmed' where r.id = v_request.id;
    return jsonb_build_object('ok', false, 'code', 'deletion_target_unconfirmed');
  end if;

  update public.account_deletion_requests r
    set status = 'processing', processing_started_at = coalesce(r.processing_started_at, now()),
        attempt_count = r.attempt_count + 1, last_attempt_at = clock_timestamp(), last_error_code = null,
        processor_lock_id = gen_random_uuid(), processor_user_id = v_user
    where r.id = v_request.id returning r.* into v_request;
  update public.profiles set account_status = 'suspended', updated_at = now()
    where id = v_user and account_status <> 'closed';
  delete from auth.refresh_tokens where user_id = v_user::text;
  delete from auth.sessions where user_id = v_user;
  return jsonb_build_object('ok', true, 'request', jsonb_build_object(
    'id',v_request.id,'user_id',v_user,'attempt_count',v_request.attempt_count,
    'processor_lock_id',v_request.processor_lock_id));
end;
$$;

create or replace function public.service_complete_account_deletion_request(
  p_request_id uuid, p_processor_lock_id uuid, p_retention_summary text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_request public.account_deletion_requests%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'service_role_required');
  end if;
  select r.* into v_request from public.account_deletion_requests r
    where r.id = p_request_id for update;
  if not public.service_assert_account_deletion_lease(p_request_id, p_processor_lock_id) then
    return jsonb_build_object('ok', false, 'code', 'deletion_lock_mismatch');
  end if;
  if v_request.user_id is not null or
    exists (select 1 from auth.users where id = v_request.processor_user_id) or
    exists (select 1 from auth.identities where user_id = v_request.processor_user_id) or
    exists (select 1 from auth.sessions where user_id = v_request.processor_user_id) or
    exists (select 1 from auth.refresh_tokens where user_id = v_request.processor_user_id::text) or
    exists (select 1 from storage.objects o where o.owner_id = v_request.processor_user_id::text
              or o.owner = v_request.processor_user_id)
  then
    return jsonb_build_object('ok', false, 'code', 'deletion_absence_unconfirmed');
  end if;
  update public.account_deletion_requests r set status = 'completed', completed_at = now(),
    retention_summary = left(btrim(p_retention_summary),1000), last_error_code = null,
    processor_lock_id = null, processor_user_id = null,
    requester_fingerprint = encode(extensions.gen_random_bytes(32), 'hex')
    where r.id = p_request_id;
  return jsonb_build_object('ok', true, 'request_id', p_request_id);
end;
$$;

create or replace function public.service_fail_account_deletion_request(
  p_request_id uuid, p_processor_lock_id uuid, p_error_code text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_code text := lower(btrim(coalesce(p_error_code, 'deletion_worker_failed')));
  v_status text;
begin
  if auth.role() is distinct from 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'service_role_required');
  end if;
  if v_code !~ '^[a-z][a-z0-9_]{2,63}$' then v_code := 'deletion_worker_failed'; end if;
  update public.account_deletion_requests r set
    status = case when r.attempt_count >= 5 then 'failed' else 'retry_pending' end,
    last_error_code = v_code, processor_lock_id = null
    where r.id = p_request_id and r.status = 'processing' and r.processor_lock_id = p_processor_lock_id
      and r.last_attempt_at > clock_timestamp() - interval '15 minutes'
    returning r.status into v_status;
  if v_status is null then return jsonb_build_object('ok', false, 'code', 'deletion_lock_mismatch'); end if;
  if v_status = 'failed' then
    begin
      perform private.mort_notify_staff_account_deletion(p_request_id, 'failed');
    exception when others then
      null;
    end;
  end if;
  return jsonb_build_object('ok', true, 'request_id', p_request_id, 'status', v_status);
end;
$$;

-- Preserve any owned evidence or unknown bucket pending a reviewed retention rule.
create or replace function private.mort_deletion_storage_retention(p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from storage.objects o
    where (o.owner_id = p_user_id::text or o.owner = p_user_id)
      and o.bucket_id not in ('profile-avatars'));
$$;
revoke all on function private.mort_deletion_storage_retention(uuid) from public, anon, authenticated;

create table if not exists private.account_deletion_legal_holds (
  id uuid primary key default gen_random_uuid(),
  subject_id uuid references public.profiles(id) on delete set null,
  category text not null check (category in ('legal','safety','financial','regulatory')),
  case_reference text not null check (length(case_reference) between 1 and 100),
  placed_at timestamptz not null default now(),
  released_at timestamptz,
  check (released_at is null or released_at >= placed_at)
);
alter table private.account_deletion_legal_holds enable row level security;
revoke all on table private.account_deletion_legal_holds from public, anon, authenticated;
create index if not exists account_deletion_active_holds_idx
  on private.account_deletion_legal_holds(subject_id) where released_at is null;

-- A database CASCADE is referential behavior, not a retention decision: treat
-- every unreviewed application cascade as a hold.
create or replace function private.mort_deletion_unapproved_application_cascades(p_user_id uuid)
returns text[] language plpgsql stable security definer set search_path = '' as $$
declare
  fk record;
  populated boolean;
  blockers text[] := '{}';
begin
  for fk in
    select distinct n.nspname sch, child.relname tbl, attr.attname col
    from pg_catalog.pg_constraint c
    join pg_catalog.pg_class child on child.oid = c.conrelid
    join pg_catalog.pg_namespace n on n.oid = child.relnamespace
    join pg_catalog.pg_attribute parent_attr
      on parent_attr.attrelid = c.confrelid and parent_attr.attname = 'id'
    left join pg_catalog.pg_attribute attr
      on attr.attrelid = child.oid
      and attr.attnum = c.conkey[array_position(c.confkey,parent_attr.attnum)]
    where c.contype = 'f' and c.confdeltype = 'c'
      and c.confrelid in ('auth.users'::regclass, 'public.profiles'::regclass)
      and n.nspname in ('public','private')
      and not coalesce((
        c.confrelid = 'auth.users'::regclass and c.conrelid = 'public.profiles'::regclass
        and cardinality(c.conkey) = 1 and attr.attname = 'id'
      ),false)
      and not coalesce((
        c.confrelid = 'public.profiles'::regclass and cardinality(c.conkey) = 1
        and (n.nspname, child.relname, attr.attname) in (
          ('public','notification_preferences','user_id'),
          ('public','saved_jobs','user_id')
        )
      ),false)
  loop
    if fk.col is null then
      execute format('select exists (select 1 from %I.%I)', fk.sch, fk.tbl) into populated;
    else
      execute format('select exists (select 1 from %I.%I where %I = $1)', fk.sch, fk.tbl, fk.col)
        into populated using p_user_id;
    end if;
    if populated then blockers := array_append(blockers, fk.sch || '.' || fk.tbl); end if;
  end loop;
  return (select coalesce(array_agg(distinct item order by item), '{}') from unnest(blockers) item);
end;
$$;
revoke all on function private.mort_deletion_unapproved_application_cascades(uuid) from public, anon, authenticated;

create or replace function private.mort_deletion_protected_history(p_user_id uuid)
returns text[] language plpgsql stable security definer set search_path = '' as $$
declare
  target record;
  has_records boolean;
  blockers text[] := private.mort_deletion_unapproved_application_cascades(p_user_id);
begin
  if exists (select 1 from private.account_deletion_legal_holds h
      where h.subject_id = p_user_id and h.released_at is null) then
    blockers := array_append(blockers,'private.account_deletion_legal_holds');
  end if;
  for target in select * from (values
    ('private','verification_provider_results','user_id'),
    ('public','verification_cases','user_id'),
    ('public','consents','user_id'),
    ('public','job_safety_checkins','adult_user_id'),
    ('public','job_safety_checkins','teen_user_id'),
    ('public','role_requests','user_id'),
    ('public','team_hustles','poster_id')
  ) as protected(sch,tbl,col)
  loop
    execute format('select exists (select 1 from %I.%I where %I = $1)',target.sch,target.tbl,target.col)
      into has_records using p_user_id;
    if has_records then blockers := array_append(blockers,target.sch || '.' || target.tbl); end if;
  end loop;
  return (select coalesce(array_agg(distinct item order by item), '{}') from unnest(blockers) item);
end;
$$;
revoke all on function private.mort_deletion_protected_history(uuid) from public, anon, authenticated;

create or replace function private.mort_deletion_protect_profile_history()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  lock table private.account_deletion_legal_holds in share mode;
  if exists (select 1 from private.account_deletion_legal_holds h where h.subject_id = old.id and h.released_at is null)
    or (
      exists (select 1 from public.account_deletion_requests r
              where r.processor_user_id = old.id and r.status = 'processing')
      and cardinality(private.mort_deletion_protected_history(old.id)) > 0
    )
  then
    raise exception 'account_deletion_protected_history' using errcode = '23503';
  end if;
  return old;
end;
$$;
revoke all on function private.mort_deletion_protect_profile_history() from public, anon, authenticated;
drop trigger if exists mort_deletion_protect_profile_history on public.profiles;
create trigger mort_deletion_protect_profile_history before delete on public.profiles
  for each row execute function private.mort_deletion_protect_profile_history();

create or replace function private.mort_deletion_protect_auth_history()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.account_deletion_requests r
      where r.processor_user_id = old.id and r.status = 'processing')
    and cardinality(private.mort_deletion_protected_history(old.id)) > 0
  then
    raise exception 'account_deletion_protected_history' using errcode = '23503';
  end if;
  return old;
end;
$$;
revoke all on function private.mort_deletion_protect_auth_history() from public, anon, authenticated;
drop trigger if exists mort_deletion_protect_auth_history on auth.users;
create trigger mort_deletion_protect_auth_history before delete on auth.users
  for each row execute function private.mort_deletion_protect_auth_history();

create or replace function public.service_check_account_deletion_financial_retention(p_user_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_blockers text[];
begin
  if auth.role() is distinct from 'service_role' then
    raise insufficient_privilege using message = 'service_role_required';
  end if;
  v_blockers := private.mort_account_deletion_retention_blockers(p_user_id)
    || private.mort_deletion_protected_history(p_user_id);
  if private.mort_deletion_storage_retention(p_user_id) then
    v_blockers := array_append(v_blockers, 'storage.retention_review');
  end if;
  return jsonb_build_object('ok',true,'retention_review_required',cardinality(v_blockers)>0);
end;
$$;

create or replace function public.service_hold_account_deletion_for_financial_retention(
  p_request_id uuid, p_processor_lock_id uuid
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_request public.account_deletion_requests%rowtype;
  v_blockers text[];
begin
  if auth.role() is distinct from 'service_role' then
    raise insufficient_privilege using message = 'service_role_required';
  end if;
  select r.* into v_request from public.account_deletion_requests r where r.id = p_request_id for update;
  if not public.service_assert_account_deletion_lease(p_request_id,p_processor_lock_id) then
    return jsonb_build_object('ok',false,'code','deletion_lock_mismatch');
  end if;
  v_blockers := private.mort_account_deletion_retention_blockers(v_request.processor_user_id)
    || private.mort_deletion_protected_history(v_request.processor_user_id);
  if private.mort_deletion_storage_retention(v_request.processor_user_id) then
    v_blockers := array_append(v_blockers,'storage.retention_review');
  end if;
  if cardinality(v_blockers) = 0 then
    return jsonb_build_object('ok',false,'code','deletion_lock_or_retention_mismatch');
  end if;
  update public.account_deletion_requests r set status = 'retention_review',
    last_error_code = 'retention_review_required', retention_blockers = v_blockers,
    retention_summary = 'Some records require a retention review. Your request is paused.',
    processor_lock_id = null, processor_user_id = null where r.id = p_request_id;
  begin
    perform private.mort_notify_staff_account_deletion(p_request_id, 'retention_review');
  exception when others then
    null;
  end;
  return jsonb_build_object('ok',true,'request_id',p_request_id,'status','retention_review');
end;
$$;

create or replace function public.service_list_account_deletion_storage_objects(
  p_user_id uuid, p_limit integer default 500
)
returns table(bucket_id text, object_name text)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise insufficient_privilege using message = 'service_role_required';
  end if;
  return query select o.bucket_id,o.name from storage.objects o
    where o.bucket_id = 'profile-avatars' and (o.owner_id = p_user_id::text or o.owner = p_user_id)
    order by o.bucket_id,o.name limit least(greatest(coalesce(p_limit,500),1),500);
end;
$$;

-- ---------------------------------------------------------------------------
-- Staff queue: admins see and handle requests (users are suspended meanwhile).
-- ---------------------------------------------------------------------------
create or replace function public.mort_admin_list_account_deletion_requests_v1(
  p_status text default null, p_limit integer default 50
)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.has_staff_role(array['admin']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'admin_required');
  end if;
  return jsonb_build_object('ok', true, 'requests', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'status', r.status, 'source', r.source,
      'requested_at', r.requested_at, 'attempt_count', r.attempt_count,
      'last_error_code', r.last_error_code, 'retention_blockers', r.retention_blockers,
      'previous_account_status', r.previous_account_status,
      'current_account_status', p.account_status, 'role', p.role,
      'display_name', p.display_name, 'email', u.email
    ) order by r.requested_at desc)
    from (
      select * from public.account_deletion_requests q
      where p_status is null or q.status = p_status
      order by q.requested_at desc
      limit least(greatest(coalesce(p_limit, 50), 1), 200)
    ) r
    left join public.profiles p on p.id = coalesce(r.user_id, r.processor_user_id)
    left join auth.users u on u.id = p.id
  ), '[]'::jsonb));
end;
$$;

create or replace function public.mort_admin_resolve_account_deletion_request_v1(
  p_request_id uuid, p_action text, p_note text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_note text := btrim(coalesce(p_note, ''));
  v_request public.account_deletion_requests%rowtype;
begin
  if not private.has_staff_role(array['admin']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'admin_required');
  end if;
  if p_action is distinct from 'restore_account' then
    return jsonb_build_object('ok', false, 'code', 'invalid_action');
  end if;
  if char_length(v_note) < 5 or char_length(v_note) > 500 then
    return jsonb_build_object('ok', false, 'code', 'note_required');
  end if;

  select r.* into v_request from public.account_deletion_requests r
    where r.id = p_request_id for update;
  if v_request.id is null then
    return jsonb_build_object('ok', false, 'code', 'request_not_found');
  end if;
  if v_request.status not in ('requested', 'retention_review', 'failed') then
    return jsonb_build_object('ok', false, 'code', 'request_not_resolvable');
  end if;
  if v_request.user_id is null
     or not exists (select 1 from public.profiles where id = v_request.user_id) then
    return jsonb_build_object('ok', false, 'code', 'account_unavailable');
  end if;
  if v_request.previous_account_status not in ('pending', 'active') then
    return jsonb_build_object('ok', false, 'code', 'previous_status_unavailable');
  end if;

  update public.account_deletion_requests r
    set status = 'cancelled', cancelled_at = now(), processor_lock_id = null,
        processor_user_id = null,
        retention_summary = 'Closed after staff review; the account was restored.'
    where r.id = v_request.id;
  update public.profiles
    set account_status = v_request.previous_account_status, updated_at = now()
    where id = v_request.user_id and account_status = 'suspended';

  insert into public.admin_audit_log (actor_id, action, target_type, target_id, reason, metadata)
  values (auth.uid(), 'account_deletion_request_restored', 'account_deletion_request',
          v_request.id::text, v_note,
          jsonb_build_object('previous_status', v_request.status,
                             'restored_account_status', v_request.previous_account_status));

  return jsonb_build_object('ok', true, 'request_id', v_request.id, 'status', 'cancelled');
end;
$$;

revoke all on function public.mort_admin_list_account_deletion_requests_v1(text, integer) from public, anon;
revoke all on function public.mort_admin_resolve_account_deletion_request_v1(uuid, text, text) from public, anon;
grant execute on function public.mort_admin_list_account_deletion_requests_v1(text, integer) to authenticated;
grant execute on function public.mort_admin_resolve_account_deletion_request_v1(uuid, text, text) to authenticated;

-- Re-assert client/service grants on the replaced functions.
revoke all on function public.get_my_account_deletion_request() from public, anon;
revoke all on function public.request_account_deletion(text) from public, anon;
revoke all on function public.cancel_account_deletion_request() from public, anon;
grant execute on function public.get_my_account_deletion_request() to authenticated;
grant execute on function public.request_account_deletion(text) to authenticated;
grant execute on function public.cancel_account_deletion_request() to authenticated;

revoke all on function public.service_claim_account_deletion_request(uuid) from public, anon, authenticated;
revoke all on function public.service_complete_account_deletion_request(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.service_fail_account_deletion_request(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.service_list_account_deletion_storage_objects(uuid, integer) from public, anon, authenticated;
revoke all on function public.service_check_account_deletion_financial_retention(uuid) from public, anon, authenticated;
revoke all on function public.service_hold_account_deletion_for_financial_retention(uuid, uuid) from public, anon, authenticated;
grant execute on function public.service_claim_account_deletion_request(uuid) to service_role;
grant execute on function public.service_complete_account_deletion_request(uuid, uuid, text) to service_role;
grant execute on function public.service_fail_account_deletion_request(uuid, uuid, text) to service_role;
grant execute on function public.service_list_account_deletion_storage_objects(uuid, integer) to service_role;
grant execute on function public.service_check_account_deletion_financial_retention(uuid) to service_role;
grant execute on function public.service_hold_account_deletion_for_financial_retention(uuid, uuid) to service_role;

notify pgrst, 'reload schema';
