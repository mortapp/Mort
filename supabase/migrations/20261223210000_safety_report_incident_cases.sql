-- Restore independent incident cases for the generic safety_reports path.
-- submit_safety_report_v2 writes public.safety_reports, while the original
-- incident trigger still listens on public.reports. Two unrelated reports
-- must open two case records, and urgent reports must alert authorized staff.
-- This file is for the generic local chain only. Production does not have
-- public.safety_incidents in the 2026-11-12 catalog.

alter table public.safety_reports
  add column if not exists incident_id uuid;

alter table public.safety_incidents
  add column if not exists initial_safety_report_id uuid;

do $fk$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'safety_reports_incident_id_fkey'
  ) then
    alter table public.safety_reports
      add constraint safety_reports_incident_id_fkey
      foreign key (incident_id) references public.safety_incidents(id)
      on delete set null;
  end if;
  if not exists (
    select 1
    from pg_constraint
    where conname = 'safety_incidents_initial_safety_report_id_key'
  ) then
    alter table public.safety_incidents
      add constraint safety_incidents_initial_safety_report_id_key
      unique (initial_safety_report_id);
  end if;
  if not exists (
    select 1
    from pg_constraint
    where conname = 'safety_incidents_initial_safety_report_id_fkey'
  ) then
    alter table public.safety_incidents
      add constraint safety_incidents_initial_safety_report_id_fkey
      foreign key (initial_safety_report_id) references public.safety_reports(id)
      on delete restrict;
  end if;
end
$fk$;

create or replace function private.create_incident_for_safety_report()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_incident public.safety_incidents%rowtype;
  v_category public.safety_report_category;
  v_severity public.safety_incident_severity;
  v_priority smallint;
  v_sla interval;
begin
  if new.incident_id is not null then
    return new;
  end if;

  begin
    v_category := new.reported_category::public.safety_report_category;
  exception
    when invalid_text_representation then
      v_category := 'other_urgent_concern';
  end;

  v_severity := case new.severity
    when 'critical' then 'critical'::public.safety_incident_severity
    when 'high' then 'high'::public.safety_incident_severity
    when 'low' then 'low'::public.safety_incident_severity
    else 'moderate'::public.safety_incident_severity
  end;
  v_priority := case v_severity
    when 'critical' then 1
    when 'high' then 2
    when 'moderate' then 3
    else 4
  end;
  v_sla := case v_severity
    when 'critical' then interval '15 minutes'
    when 'high' then interval '2 hours'
    when 'moderate' then interval '24 hours'
    else interval '72 hours'
  end;

  insert into public.safety_incidents (
    initial_safety_report_id, reporter_id, subject_user_id, job_id, application_id,
    category, severity, immediate_danger, priority, sla_due_at,
    preservation_status
  ) values (
    new.id, new.reporter_id, new.reported_user_id, new.job_id, new.application_id,
    v_category, v_severity, new.immediate_danger, v_priority, now() + v_sla,
    'preserve_relevant_records'
  ) returning * into v_incident;

  update public.safety_reports
  set incident_id = v_incident.id
  where id = new.id;

  if new.reporter_id is not null then
    insert into public.incident_participants (
      incident_id, user_id, participant_role
    ) values (
      v_incident.id, new.reporter_id, 'reporter'
    ) on conflict do nothing;
  end if;
  if new.reported_user_id is not null
     and new.reported_user_id is distinct from new.reporter_id then
    insert into public.incident_participants (
      incident_id, user_id, participant_role
    ) values (
      v_incident.id, new.reported_user_id, 'accused_person'
    ) on conflict do nothing;
  end if;

  insert into public.incident_timeline_events (
    incident_id, actor_id, event_type, public_status_note, event_data
  ) values (
    v_incident.id,
    new.reporter_id,
    'report_submitted',
    'Report received and queued for safety review.',
    jsonb_build_object('severity', v_severity, 'category', v_category)
  );

  return new;
end;
$$;

drop trigger if exists safety_reports_create_incident_case on public.safety_reports;
create trigger safety_reports_create_incident_case
after insert on public.safety_reports
for each row execute function private.create_incident_for_safety_report();

revoke all on function private.create_incident_for_safety_report()
  from public, anon, authenticated;

-- Return the isolated incident case created for each safety report.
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
  v_incident public.safety_incidents%rowtype;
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
    select * into v_incident
    from public.safety_incidents incident
    where incident.id = v_existing.incident_id
       or incident.initial_safety_report_id = v_existing.id;
    return jsonb_build_object(
      'ok', true,
      'report_id', v_existing.id,
      'incident_id', v_incident.id,
      'case_number', v_incident.case_number,
      'status', v_incident.status,
      'severity', v_incident.severity,
      'immediate_danger', v_existing.immediate_danger,
      'immediate_danger_guidance', v_existing.immediate_danger,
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

  select incident.* into v_incident
  from public.safety_reports report
  join public.safety_incidents incident on incident.id = report.incident_id
  where report.id = report_id;

  return jsonb_build_object(
    'ok', true,
    'report_id', report_id,
    'incident_id', v_incident.id,
    'case_number', v_incident.case_number,
    'status', v_incident.status,
    'severity', v_incident.severity,
    'immediate_danger', coalesce(p_immediate_danger, false),
    'immediate_danger_guidance', coalesce(p_immediate_danger, false),
    'replayed', false
  );
end;
$function$;

REVOKE EXECUTE ON FUNCTION public.submit_safety_report_v2(uuid,uuid,uuid,uuid,uuid,text,text,boolean,text,timestamp with time zone,text,text,boolean,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_safety_report_v2(uuid,uuid,uuid,uuid,uuid,text,text,boolean,text,timestamp with time zone,text,text,boolean,uuid) TO authenticated, service_role;
