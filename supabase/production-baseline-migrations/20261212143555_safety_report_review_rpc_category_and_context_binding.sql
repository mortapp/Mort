
-- Staff report status/severity changes must be atomic with an immutable audit event.
-- The internal function is not exposed through PostgREST; the public wrapper is
-- SECURITY INVOKER and delegates only after a caller-bound staff check.
create or replace function private.admin_update_safety_report_internal(
  p_report_id uuid,
  p_status text,
  p_severity text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_reason text := btrim(coalesce(p_reason, ''));
  v_before public.safety_reports%rowtype;
  v_after public.safety_reports%rowtype;
begin
  if v_actor is null
    or not private.has_staff_role(array['admin', 'moderator']::public.mort_role[])
  then
    return jsonb_build_object('ok', false, 'code', 'staff_required');
  end if;

  if p_report_id is null then
    return jsonb_build_object('ok', false, 'code', 'report_id_required');
  end if;

  if p_status is null or p_status not in ('open', 'triaged', 'investigating', 'resolved', 'dismissed') then
    return jsonb_build_object('ok', false, 'code', 'invalid_status');
  end if;

  if p_severity is null or p_severity not in ('low', 'normal', 'high', 'critical') then
    return jsonb_build_object('ok', false, 'code', 'invalid_severity');
  end if;

  if char_length(v_reason) < 10 or char_length(v_reason) > 1000 then
    return jsonb_build_object('ok', false, 'code', 'audit_reason_invalid');
  end if;

  select *
    into v_before
    from public.safety_reports
   where id = p_report_id
   for update;

  if not found then
    return jsonb_build_object('ok', false, 'code', 'report_not_found');
  end if;

  if v_before.reporter_id = v_actor or v_before.reported_user_id = v_actor then
    return jsonb_build_object('ok', false, 'code', 'staff_conflict_of_interest');
  end if;

  if v_before.status = p_status and v_before.severity = p_severity then
    return jsonb_build_object(
      'ok', true,
      'unchanged', true,
      'report_id', p_report_id,
      'status', v_before.status,
      'severity', v_before.severity
    );
  end if;

  update public.safety_reports
     set status = p_status,
         severity = p_severity,
         updated_at = now(),
         resolved_at = case
           when p_status in ('resolved', 'dismissed') then coalesce(resolved_at, now())
           else null
         end
   where id = p_report_id
   returning * into v_after;

  insert into public.admin_audit_log (
    actor_id,
    action,
    target_type,
    target_id,
    reason,
    metadata
  )
  values (
    v_actor,
    'safety_report_review_updated',
    'safety_report',
    p_report_id::text,
    v_reason,
    jsonb_build_object(
      'before', jsonb_build_object(
        'status', v_before.status,
        'severity', v_before.severity
      ),
      'after', jsonb_build_object(
        'status', v_after.status,
        'severity', v_after.severity
      )
    )
  );

  return jsonb_build_object(
    'ok', true,
    'unchanged', false,
    'report_id', p_report_id,
    'status', v_after.status,
    'severity', v_after.severity,
    'resolved_at', v_after.resolved_at
  );
end;
$function$;

revoke all on function private.admin_update_safety_report_internal(uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function private.admin_update_safety_report_internal(uuid, text, text, text)
  to authenticated;

create or replace function public.admin_update_safety_report_v1(
  p_report_id uuid,
  p_status text,
  p_severity text,
  p_reason text
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.admin_update_safety_report_internal(
    p_report_id,
    p_status,
    p_severity,
    p_reason
  );
$function$;

revoke all on function public.admin_update_safety_report_v1(uuid, text, text, text)
  from public, anon;
grant execute on function public.admin_update_safety_report_v1(uuid, text, text, text)
  to authenticated;

-- Retain the precise client-selected safety reason separately from the
-- coarse category constrained by the existing production safety_reports table.
-- The original category lets staff distinguish threats, stalking, grooming,
-- PII requests, etc. without widening or dropping the existing DB constraint.

alter table public.safety_reports
  add column if not exists reported_category text not null default 'other_urgent_concern';

-- Backfill rows created before reported_category existed. Their coarse category
-- is the best available exact value; new rows preserve the canonical client reason.
update public.safety_reports
   set reported_category = category
 where reported_category = 'other_urgent_concern'
   and category in (
     'harassment','unsafe_meeting','scam','inappropriate_content',
     'privacy','underage_concern','payment','other'
   )
   and category <> 'other';

alter table public.safety_reports
  drop constraint if exists safety_reports_reported_category_check;
alter table public.safety_reports
  add constraint safety_reports_reported_category_check
  check (reported_category = any (array['harassment', 'sexual_harassment', 'sexual_conduct', 'stalking', 'threats', 'assault', 'attempted_assault', 'coercion', 'kidnapping_abduction_concern', 'inappropriate_touching', 'property_damage', 'theft', 'scam', 'nonpayment', 'underpayment', 'false_accusation', 'blackmail', 'discrimination', 'hate_speech', 'intoxication', 'weapons', 'unsafe_job_conditions', 'unexpected_people', 'unexpected_location', 'off_platform_pressure', 'personal_information_request', 'repeated_unwanted_contact', 'inappropriate_images', 'child_safety_concern', 'adult_safety_concern', 'identity_mismatch', 'impersonation', 'fake_document', 'account_sharing', 'payment_threat', 'doxxing', 'other_urgent_concern', 'unsafe_meeting', 'inappropriate_content', 'privacy', 'underage_concern', 'payment', 'other']::text[]));

-- Forward repair: bind every supplied safety-report artifact to one common job context.
-- The original RPC migration is already applied in production; editing it alone would
-- not update the live function. This forward migration deliberately replaces the RPC.

CREATE OR REPLACE FUNCTION public.submit_safety_report_v2(
  p_target_user_id uuid,
  p_target_job_id uuid,
  p_target_message_id uuid,
  p_target_review_id uuid,
  p_application_id uuid,
  p_category text,
  p_severity text,
  p_immediate_danger boolean,
  p_details text,
  p_occurred_at timestamp with time zone,
  p_location_type text,
  p_desired_outcome text,
  p_confidential_safety_feedback boolean,
  p_client_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  reporter uuid := auth.uid();
  report_id uuid;
  v_reported_category text := lower(btrim(coalesce(p_category, '')));
  v_category text;
  v_server_severity text := 'normal';
  clean_details text := btrim(coalesce(p_details, ''));
  clean_location_type text := nullif(btrim(coalesce(p_location_type, '')), '');
  clean_desired_outcome text := nullif(btrim(coalesce(p_desired_outcome, '')), '');
  v_existing public.safety_reports%rowtype;
  v_count integer;
  v_context_job_id uuid;
  v_related_job_id uuid;
  v_context_found boolean := false;
begin
  if reporter is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'client_request_id_required');
  end if;
  if p_target_user_id = reporter then
    return jsonb_build_object('ok', false, 'code', 'cannot_report_self');
  end if;
  if char_length(clean_details) < 10 or char_length(clean_details) > 4000 then
    return jsonb_build_object('ok', false, 'code', 'safety_report_details_invalid');
  end if;
  if v_reported_category = '' or v_reported_category not in ('harassment', 'sexual_harassment', 'sexual_conduct', 'stalking', 'threats', 'assault', 'attempted_assault', 'coercion', 'kidnapping_abduction_concern', 'inappropriate_touching', 'property_damage', 'theft', 'scam', 'nonpayment', 'underpayment', 'false_accusation', 'blackmail', 'discrimination', 'hate_speech', 'intoxication', 'weapons', 'unsafe_job_conditions', 'unexpected_people', 'unexpected_location', 'off_platform_pressure', 'personal_information_request', 'repeated_unwanted_contact', 'inappropriate_images', 'child_safety_concern', 'adult_safety_concern', 'identity_mismatch', 'impersonation', 'fake_document', 'account_sharing', 'payment_threat', 'doxxing', 'other_urgent_concern', 'unsafe_meeting', 'inappropriate_content', 'privacy', 'underage_concern', 'payment', 'other') then
    return jsonb_build_object('ok', false, 'code', 'safety_report_category_invalid');
  end if;
  if p_severity is null or p_severity not in ('low', 'moderate', 'normal', 'high', 'critical') then
    return jsonb_build_object('ok', false, 'code', 'safety_report_severity_invalid');
  end if;

  -- Keep the original reason for triage, while mapping it into one of the
  -- existing eight production categories so the established table constraint
  -- and staff queue remain compatible.
  v_category := case
    when v_reported_category in (
      'harassment', 'sexual_harassment', 'stalking', 'threats', 'assault',
      'attempted_assault', 'coercion', 'kidnapping_abduction_concern',
      'inappropriate_touching', 'property_damage', 'theft', 'false_accusation',
      'blackmail', 'discrimination', 'hate_speech', 'repeated_unwanted_contact'
    ) then 'harassment'
    when v_reported_category in ('sexual_conduct', 'inappropriate_images')
      then 'inappropriate_content'
    when v_reported_category in ('scam', 'identity_mismatch', 'impersonation', 'fake_document', 'account_sharing')
      then 'scam'
    when v_reported_category in ('nonpayment', 'underpayment', 'payment_threat')
      then 'payment'
    when v_reported_category in ('personal_information_request', 'doxxing')
      then 'privacy'
    when v_reported_category in (
      'unsafe_job_conditions', 'unexpected_people', 'unexpected_location',
      'weapons', 'intoxication', 'off_platform_pressure'
    ) then 'unsafe_meeting'
    when v_reported_category = 'child_safety_concern'
      then 'underage_concern'
    when v_reported_category in (
      'unsafe_meeting', 'inappropriate_content', 'privacy',
      'underage_concern', 'payment', 'other', 'other_urgent_concern'
    ) then case when v_reported_category = 'other_urgent_concern' then 'other' else v_reported_category end
    when v_reported_category = 'adult_safety_concern' then 'other'
    else 'other'
  end;

  -- Determine initial triage priority from server-observed danger signals,
  -- never from the caller-supplied p_severity value.
  if coalesce(p_immediate_danger, false) then
    v_server_severity := 'critical';
  elsif v_reported_category in (
    'kidnapping_abduction_concern', 'assault', 'attempted_assault',
    'sexual_harassment', 'sexual_conduct', 'inappropriate_touching',
    'inappropriate_images', 'child_safety_concern', 'weapons', 'threats',
    'stalking', 'coercion', 'blackmail', 'doxxing'
  ) then
    v_server_severity := 'high';
  end if;

  -- p_severity is accepted for compatibility with existing clients, but a
  -- submitter cannot set moderation priority; priority is server-derived
  -- above and can later be changed only by authorized staff.

  -- Private artifacts can only be reported by someone who participated in them.
  if p_target_message_id is not null and not exists (
    select 1
    from public.messages message
    join public.conversation_members member
      on member.conversation_id = message.conversation_id
    where message.id = p_target_message_id
      and member.user_id = reporter
      and (
        p_target_user_id is null
        or exists (
          select 1 from public.conversation_members target_member
          where target_member.conversation_id = message.conversation_id
            and target_member.user_id = p_target_user_id
        )
      )
  ) then
    return jsonb_build_object('ok', false, 'code', 'report_target_not_authorized');
  end if;
  if p_application_id is not null and not exists (
    select 1
    from public.job_applications application
    join public.jobs job on job.id = application.job_id
    where application.id = p_application_id
      and (
        application.applicant_id = reporter
        or job.poster_id = reporter
      )
      and (
        p_target_user_id is null
        or (application.applicant_id = reporter and job.poster_id = p_target_user_id)
        or (job.poster_id = reporter and application.applicant_id = p_target_user_id)
      )
  ) then
    return jsonb_build_object('ok', false, 'code', 'report_target_not_authorized');
  end if;
  if p_target_review_id is not null and not exists (
    select 1
    from public.reviews review
    where review.id = p_target_review_id
      and (review.reviewer_id = reporter or review.subject_id = reporter)
      and (
        p_target_user_id is null
        or (review.reviewer_id = reporter and review.subject_id = p_target_user_id)
        or (review.subject_id = reporter and review.reviewer_id = p_target_user_id)
      )
  ) then
    return jsonb_build_object('ok', false, 'code', 'report_target_not_authorized');
  end if;
  if p_target_job_id is not null and not exists (
    select 1
    from public.jobs job
    where job.id = p_target_job_id
      and (
        job.poster_id = reporter
        or exists (
          select 1 from public.job_applications application
          where application.job_id = job.id and application.applicant_id = reporter
        )
        or exists (
          select 1 from public.saved_jobs saved
          where saved.job_id = job.id and saved.user_id = reporter
        )
        or exists (
          select 1 from public.conversations conversation
          join public.conversation_members member on member.conversation_id = conversation.id
          where conversation.job_id = job.id and member.user_id = reporter
        )
        or (
          job.status = 'open'::public.mort_job_status
          and job.safety_review_status = 'approved'
          and exists (
            select 1 from public.profiles poster
            where poster.id = job.poster_id and poster.account_status = 'active'
          )
        )
      )
      -- If the report names a person as well as a job, the person must be the
      -- poster, the reporter's applicant counterpart, or a participant in the
      -- same job conversation. A public job ID must not be a vehicle for
      -- attaching an unrelated user's UUID to a report.
      and (
        p_target_user_id is null
        or job.poster_id = p_target_user_id
        or (
          job.poster_id = reporter
          and exists (
            select 1 from public.job_applications application
            where application.job_id = job.id
              and application.applicant_id = p_target_user_id
          )
        )
        or exists (
          select 1
          from public.conversations conversation
          join public.conversation_members reporter_member
            on reporter_member.conversation_id = conversation.id
           and reporter_member.user_id = reporter
          join public.conversation_members target_member
            on target_member.conversation_id = conversation.id
           and target_member.user_id = p_target_user_id
          where conversation.job_id = job.id
        )
      )
  ) then
    return jsonb_build_object('ok', false, 'code', 'report_target_not_authorized');
  end if;

  -- All supplied context identifiers must describe the same job. The
  -- individual authorization checks above establish participation; these
  -- bindings prevent mixing a valid message/application/review from one job
  -- with an unrelated public job in a single report.
  v_context_job_id := p_target_job_id;
  v_context_found := p_target_job_id is not null;

  if p_application_id is not null then
    select application.job_id into v_related_job_id
    from public.job_applications application
    where application.id = p_application_id;
    if v_context_found and v_context_job_id is distinct from v_related_job_id then
      return jsonb_build_object('ok', false, 'code', 'report_target_context_mismatch');
    end if;
    v_context_job_id := v_related_job_id;
    v_context_found := true;
  end if;

  if p_target_message_id is not null then
    select conversation.job_id into v_related_job_id
    from public.messages message
    join public.conversations conversation
      on conversation.id = message.conversation_id
    where message.id = p_target_message_id;
    if v_context_found and v_context_job_id is distinct from v_related_job_id then
      return jsonb_build_object('ok', false, 'code', 'report_target_context_mismatch');
    end if;
    v_context_job_id := v_related_job_id;
    v_context_found := true;
  end if;

  if p_target_review_id is not null then
    select review.job_id into v_related_job_id
    from public.reviews review
    where review.id = p_target_review_id;
    if v_context_found and v_context_job_id is distinct from v_related_job_id then
      return jsonb_build_object('ok', false, 'code', 'report_target_context_mismatch');
    end if;
    v_context_job_id := v_related_job_id;
    v_context_found := true;
  end if;

  -- Serialize retries for the same request ID before applying rate limits.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(reporter::text || ':safety-report-request:' || p_client_request_id::text, 0)
  );
  select * into v_existing
  from public.safety_reports report
  where report.reporter_id = reporter
    and report.client_request_id = p_client_request_id
  for update;
  if found then
    if v_existing.reported_user_id is distinct from p_target_user_id
      or v_existing.job_id is distinct from p_target_job_id
      or v_existing.message_id is distinct from p_target_message_id
      or v_existing.target_review_id is distinct from p_target_review_id
      or v_existing.application_id is distinct from p_application_id
      or v_existing.category is distinct from v_category
      or v_existing.reported_category is distinct from v_reported_category
      -- Severity is assigned by staff, not the submitter; it is not part of the client replay payload.
      or v_existing.immediate_danger is distinct from coalesce(p_immediate_danger, false)
      or v_existing.description is distinct from clean_details
      or v_existing.occurred_at is distinct from p_occurred_at
      or v_existing.location_type is distinct from clean_location_type
      or v_existing.desired_outcome is distinct from clean_desired_outcome
      or v_existing.confidential_safety_feedback is distinct from coalesce(p_confidential_safety_feedback, false) then
      return jsonb_build_object('ok', false, 'code', 'safety_request_payload_mismatch');
    end if;
    return jsonb_build_object(
      'ok', true,
      'report_id', v_existing.id,
      'immediate_danger', v_existing.immediate_danger,
      'replayed', true
    );
  end if;

  -- Urgent reports have a separate, more generous throttle so the ordinary
  -- daily limit cannot suppress a time-sensitive safety report.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(reporter::text || ':safety-report-limit:' || coalesce(p_immediate_danger, false)::text, 0)
  );
  if coalesce(p_immediate_danger, false) then
    select count(*) into v_count
    from public.safety_reports report
    where report.reporter_id = reporter
      and report.immediate_danger
      and report.created_at >= now() - interval '1 hour';
    if v_count >= 20 then
      return jsonb_build_object(
        'ok', false, 'code', 'urgent_safety_rate_limited',
        'emergency_guidance_required', true
      );
    end if;
  else
    select count(*) into v_count
    from public.safety_reports report
    where report.reporter_id = reporter
      and not report.immediate_danger
      and report.created_at >= now() - interval '1 day';
    if v_count >= 15 then
      return jsonb_build_object('ok', false, 'code', 'safety_report_rate_limited');
    end if;
  end if;

  insert into public.safety_reports (
    reporter_id, reported_user_id, job_id, message_id, target_review_id,
    application_id, category, reported_category, description, status, severity, immediate_danger,
    occurred_at, location_type, desired_outcome, confidential_safety_feedback,
    client_request_id
  ) values (
    reporter, p_target_user_id, p_target_job_id, p_target_message_id,
    p_target_review_id, p_application_id, v_category, v_reported_category, clean_details, 'open',
    v_server_severity, coalesce(p_immediate_danger, false), p_occurred_at,
    clean_location_type, clean_desired_outcome,
    coalesce(p_confidential_safety_feedback, false), p_client_request_id
  ) returning id into report_id;

  return jsonb_build_object(
    'ok', true,
    'report_id', report_id,
    'immediate_danger', coalesce(p_immediate_danger, false),
    'replayed', false
  );
end;
$function$;

REVOKE EXECUTE ON FUNCTION public.submit_safety_report_v2(uuid,uuid,uuid,uuid,uuid,text,text,boolean,text,timestamp with time zone,text,text,boolean,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_safety_report_v2(uuid,uuid,uuid,uuid,uuid,text,text,boolean,text,timestamp with time zone,text,text,boolean,uuid) TO authenticated, service_role;
