-- Production-shaped staff operations and guardian-pause compatibility.
-- Pending explicit production approval. Do not apply from this branch.
-- Forward-only. Does not drop objects, disable RLS, or change ages 13-17.
--
-- Production stores reports in public.safety_reports and guardian pause on
-- public.profiles.guardian_paused. Flutter historically called generic names
-- (reports, set_teen_pause, admin_update_report_status). This file restores
-- those staff/guardian contracts against the production catalog.

create or replace function public.admin_get_moderation_record(
  p_record_type text,
  p_record_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_record jsonb;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;

  if p_record_type = 'report' then
    if not private.has_staff_role(array['admin', 'moderator']::public.mort_role[]) then
      return jsonb_build_object('ok', false, 'code', 'incident_manager_required');
    end if;
    select jsonb_build_object(
      'id', report.id,
      'status', report.status,
      'category', report.category,
      'severity', report.severity,
      'reason', report.category,
      'details', report.description,
      'immediate_danger', report.immediate_danger,
      'reporter_id', report.reporter_id,
      'target_user_id', report.reported_user_id,
      'target_job_id', report.job_id,
      'target_message_id', report.message_id,
      'target_review_id', report.target_review_id,
      'created_at', report.created_at,
      'updated_at', report.updated_at
    ) into v_record
    from public.safety_reports report
    where report.id = p_record_id;
  elsif p_record_type in ('identity_verification', 'verification_case') then
    if not private.has_staff_role(array['admin', 'moderator']::public.mort_role[]) then
      return jsonb_build_object('ok', false, 'code', 'production_identity_reviewer_required');
    end if;
    select jsonb_build_object(
      'id', verification.id,
      'user_id', verification.user_id,
      'verification_type', verification.verification_type,
      'status', verification.status,
      'provider', verification.provider,
      'submitted_at', verification.submitted_at,
      'reviewed_at', verification.reviewed_at,
      'expires_at', verification.expires_at,
      'raw_evidence_included', false
    ) into v_record
    from public.verification_cases verification
    where verification.id = p_record_id;
  else
    return jsonb_build_object('ok', false, 'code', 'unsupported_record_type');
  end if;

  if v_record is null then
    return jsonb_build_object('ok', false, 'code', 'moderation_record_not_found');
  end if;
  return jsonb_build_object('ok', true, 'record', v_record);
end;
$$;

create or replace function public.admin_update_report_status(
  p_report_id uuid,
  p_status text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_previous text;
begin
  if auth.uid() is null
     or not private.has_staff_role(array['admin', 'moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'incident_manager_required');
  end if;

  v_status := case p_status
    when 'reviewing' then 'investigating'
    when 'triaged' then 'triaged'
    when 'investigating' then 'investigating'
    when 'resolved' then 'resolved'
    when 'dismissed' then 'dismissed'
    else null
  end;
  if v_status is null then
    return jsonb_build_object('ok', false, 'code', 'report_status_invalid');
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) not between 10 and 500 then
    return jsonb_build_object('ok', false, 'code', 'decision_reason_required');
  end if;

  select report.status into v_previous
  from public.safety_reports report
  where report.id = p_report_id
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'report_not_found');
  end if;

  update public.safety_reports
  set status = v_status,
      updated_at = now(),
      resolved_at = case when v_status in ('resolved', 'dismissed') then now() else resolved_at end
  where id = p_report_id;

  insert into public.admin_audit_log (
    actor_id, action, target_type, target_id, reason, metadata
  ) values (
    auth.uid(),
    'reasoned_report_status_update',
    'safety_report',
    p_report_id::text,
    btrim(p_reason),
    jsonb_build_object('previous_status', v_previous, 'new_status', v_status)
  );

  return jsonb_build_object('ok', true, 'status', v_status);
end;
$$;

-- Compatibility wrapper for clients that still call the generic pause RPC.
-- Production enforcement stays inside mort_set_guardian_pause_v1.
create or replace function public.set_teen_pause(
  p_teen_id uuid,
  p_paused boolean,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('public.mort_set_guardian_pause_v1(uuid,boolean)') is null then
    return jsonb_build_object('ok', false, 'code', 'guardian_pause_unavailable');
  end if;
  return public.mort_set_guardian_pause_v1(p_teen_id, p_paused);
end;
$$;

revoke all on function public.admin_get_moderation_record(text, uuid) from public, anon;
revoke all on function public.admin_update_report_status(uuid, text, text) from public, anon;
revoke all on function public.set_teen_pause(uuid, boolean, text) from public, anon;
grant execute on function public.admin_get_moderation_record(text, uuid) to authenticated, service_role;
grant execute on function public.admin_update_report_status(uuid, text, text) to authenticated, service_role;
grant execute on function public.set_teen_pause(uuid, boolean, text) to authenticated, service_role;
