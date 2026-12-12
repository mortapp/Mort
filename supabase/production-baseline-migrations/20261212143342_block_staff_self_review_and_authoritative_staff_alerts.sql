-- Staff may not decide their own verification case, document attestation or
-- role request. Bodies are the exact live production definitions (2026-12-12)
-- with only the guard inserted. Also route account-deletion staff alerts
-- through the authoritative private.user_roles table instead of profiles.role.

CREATE OR REPLACE FUNCTION public.mort_review_verification_case(p_case_id uuid, p_status mort_verification_status, p_note text DEFAULT NULL::text, p_expires_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_owner uuid;
  v_snapshot public.verification_cases%rowtype;
  v_case public.verification_cases%rowtype;
  v_date_of_birth date;
  v_now timestamptz;
  v_evidence_result_id uuid;
  v_evidence_expires_at timestamptz;
begin
  if v_user is null or not private.has_staff_role(array['admin','moderator']::public.mort_role[]) then
    raise exception 'Authorized verification reviewer required';
  end if;
  if p_status not in ('verified'::public.mort_verification_status,
                      'rejected'::public.mort_verification_status,
                      'needs_review'::public.mort_verification_status,
                      'expired'::public.mort_verification_status) then
    raise exception 'Invalid review outcome';
  end if;

  -- Unlocked snapshot to discover the subject. Lock order for approvals:
  -- profile -> allowlist -> case -> provider result.
  select * into v_snapshot
  from public.verification_cases vc
  where vc.id = p_case_id;
  if not found then raise exception 'Verification case not found'; end if;
  v_owner := v_snapshot.user_id;
  if v_owner = v_user then
    raise exception 'staff_self_review_forbidden' using errcode = '42501';
  end if;

  if p_status = 'verified'::public.mort_verification_status then
    select profile.date_of_birth into v_date_of_birth
    from public.profiles profile
    where profile.id = v_owner
      for share;
    if not found or v_date_of_birth is null
       or extract(year from age(current_date, v_date_of_birth)) < 13 then
      raise exception 'minimum_age_verification_required';
    end if;

    -- Fail-closed provider allowlist: empty table means no approvals.
    perform provider.provider_key
    from private.verification_provider_allowlist provider
    where provider.provider_key = v_snapshot.provider
      and provider.verification_type = v_snapshot.verification_type
      and provider.is_enabled
    for share;
    if not found then
      raise exception 'trusted_verification_provider_unavailable';
    end if;
  end if;

  v_now := clock_timestamp();
  if p_expires_at is not null and p_expires_at <= v_now then
    raise exception 'verification_expiry_must_be_in_future';
  end if;

  -- Lock the case and refuse to apply a decision to changed details.
  select * into v_case
  from public.verification_cases vc
  where vc.id = p_case_id
    for update;
  if not found then raise exception 'Verification case not found'; end if;
  if v_case.user_id is distinct from v_snapshot.user_id
     or v_case.provider is distinct from v_snapshot.provider
     or v_case.verification_type is distinct from v_snapshot.verification_type
     or v_case.provider_reference is distinct from v_snapshot.provider_reference
     or v_case.status is distinct from v_snapshot.status
     or v_case.updated_at is distinct from v_snapshot.updated_at then
    raise exception 'verification_case_changed_retry';
  end if;

  if p_status = 'verified'::public.mort_verification_status then
    -- Case-bound evidence: same subject, provider, reference, and type;
    -- verified after submission, received after submission, not expired.
    select result.id, result.expires_at
      into v_evidence_result_id, v_evidence_expires_at
    from private.verification_provider_results result
    where result.verification_case_id = v_case.id
      and result.user_id = v_case.user_id
      and result.verification_type = v_case.verification_type
      and result.provider_key = v_case.provider
      and result.provider_reference is not distinct from v_case.provider_reference
      and result.result = 'verified'
      and result.verified_at <= v_now
      and result.verified_at >= coalesce(v_case.submitted_at, v_case.created_at)
      and result.received_at <= v_now
      and result.received_at >= coalesce(v_case.submitted_at, v_case.created_at)
      and (result.expires_at is null or result.expires_at > v_now)
    order by result.received_at desc
    limit 1
    for share;
    if not found then
      raise exception 'case_appropriate_provider_evidence_required';
    end if;
    -- The verification cannot outlive the provider evidence it rests on.
    if v_evidence_expires_at is not null
       and (p_expires_at is null or p_expires_at > v_evidence_expires_at) then
      raise exception 'review_expiry_exceeds_provider_evidence';
    end if;
  end if;

  update public.verification_cases
  set status=p_status, reviewer_id=v_user,
      reviewer_note=nullif(btrim(p_note),''),
      reviewed_at=v_now, expires_at=p_expires_at, updated_at=v_now
  where id=p_case_id;

  update public.profiles
  set verification_status = case p_status
        when 'verified' then 'verified'
        when 'rejected' then 'rejected'
        when 'needs_review' then 'pending'
        when 'expired' then 'expired'
      end,
      updated_at = now()
  where id = v_owner;

  insert into public.admin_audit_log(actor_id,action,target_type,target_id,reason,metadata)
  values (v_user,'verification_reviewed','verification_case',p_case_id::text,
          nullif(btrim(p_note),''),
          jsonb_build_object(
            'status', p_status,
            'provider_result_id', v_evidence_result_id,
            'provider_key', case when p_status = 'verified'::public.mort_verification_status then v_case.provider else null end
          ));

  if p_status = 'verified'::public.mort_verification_status then
    begin perform private.mort_queue_role_activation(v_owner);
    exception when others then insert into public.admin_audit_log(actor_id,action,target_type,target_id,reason,metadata) values(v_user,'role_activation_autoqueue_failed','profile',v_owner::text,SQLERRM,'{}'::jsonb); end;
  end if;
  return p_case_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.mort_record_staff_document_review(p_case_id uuid, p_decision text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_case public.verification_cases%rowtype;
  v_sha text;
begin
  if v_user is null or not private.has_staff_role(array['admin','moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'authorized_reviewer_required');
  end if;
  if p_decision is null or p_decision not in ('verified','rejected') then
    return jsonb_build_object('ok', false, 'code', 'invalid_decision');
  end if;

  select * into v_case
  from public.verification_cases vc
  where vc.id = p_case_id
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'case_not_found');
  end if;
  if v_case.user_id = v_user then
    return jsonb_build_object('ok', false, 'code', 'staff_self_review_forbidden');
  end if;
  if v_case.provider is distinct from 'mort_staff_review' then
    return jsonb_build_object('ok', false, 'code', 'not_staff_review_case');
  end if;
  if v_case.status not in ('pending','needs_review') then
    return jsonb_build_object('ok', false, 'code', 'case_already_decided');
  end if;
  if v_case.evidence_path is null then
    return jsonb_build_object('ok', false, 'code', 'no_evidence_document');
  end if;
  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'verification-evidence'
      and o.name = v_case.evidence_path
  ) then
    return jsonb_build_object('ok', false, 'code', 'evidence_document_missing');
  end if;
  if not exists (
    select 1 from private.verification_provider_allowlist a
    where a.provider_key = 'mort_staff_review'
      and a.verification_type = v_case.verification_type
      and a.is_enabled
  ) then
    return jsonb_build_object('ok', false, 'code', 'provider_not_allowlisted');
  end if;

  v_sha := encode(extensions.digest(convert_to(
    v_case.id::text || '|' || v_case.evidence_path || '|' || v_user::text || '|' || p_decision,
    'UTF8'), 'sha256'), 'hex');

  insert into private.verification_provider_results (
    verification_case_id, user_id, verification_type, provider_key,
    provider_reference, provider_event_id, result, evidence_sha256,
    verified_at, expires_at
  ) values (
    v_case.id, v_case.user_id, v_case.verification_type, 'mort_staff_review',
    v_case.provider_reference,
    'staff-' || v_case.id::text || '-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'),
    p_decision, v_sha,
    case when p_decision = 'verified' then clock_timestamp() else null end,
    null
  );

  insert into public.admin_audit_log (actor_id, action, target_type, target_id, reason, metadata)
  values (v_user, 'staff_document_review_recorded', 'verification_case', v_case.id::text,
          nullif(btrim(coalesce(p_note, '')), ''),
          jsonb_build_object(
            'decision', p_decision,
            'verification_type', v_case.verification_type,
            'evidence_path', v_case.evidence_path,
            'provider_key', 'mort_staff_review'));

  return jsonb_build_object('ok', true, 'decision', p_decision);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.mort_review_role_request(p_request_id uuid, p_approve boolean, p_reason text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_user uuid:=auth.uid(); v_req public.role_requests%rowtype;
begin
 if v_user is null or not private.has_staff_role(array['admin']::public.mort_role[]) then raise exception 'Administrator role required for role approval'; end if;
 if p_approve is null then raise exception 'Approval decision is required'; end if;
 select * into v_req from public.role_requests where id=p_request_id for update;
 if not found or v_req.status<>'pending' then raise exception 'Pending role request not found'; end if;
 if v_req.user_id = v_user then raise exception 'staff_self_review_forbidden' using errcode = '42501'; end if;
 if p_approve then
  if not private.mort_is_eligible_for_role_activation(v_req.user_id,v_req.requested_role) then raise exception 'Role request does not meet the required verification tracks'; end if;
  update public.profiles set role=v_req.requested_role,account_status='active',updated_at=now() where id=v_req.user_id;
  if not found then raise exception 'Profile not found'; end if;
  update public.role_requests set status='approved',reviewed_at=now(),reviewed_by=v_user,review_note=nullif(btrim(p_reason),'') where id=p_request_id;
 else update public.role_requests set status='rejected',reviewed_at=now(),reviewed_by=v_user,review_note=nullif(btrim(p_reason),'') where id=p_request_id; end if;
 insert into public.admin_audit_log(actor_id,action,target_type,target_id,reason,metadata) values(v_user,case when p_approve then 'role_request_approved' else 'role_request_rejected' end,'role_request',p_request_id::text,nullif(btrim(p_reason),''),jsonb_build_object('user_id',v_req.user_id,'requested_role',v_req.requested_role));
 return p_request_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION private.mort_notify_staff_account_deletion(p_request_id uuid, p_event text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  select distinct p.id, 'staff_account_deletion_review', v_title, v_body,
         jsonb_build_object('request_id', p_request_id, 'event', p_event)
  from private.user_roles ur
  join public.profiles p on p.id = ur.user_id
  where ur.role = 'admin'::public.mort_role
    and p.account_status = 'active'
    and (p.blocked_until is null or p.blocked_until < now());
end;
$function$
;
