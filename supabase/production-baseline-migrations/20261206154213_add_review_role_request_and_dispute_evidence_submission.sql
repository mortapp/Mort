create or replace function public.submit_role_request_v1(p_requested_role text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_role public.mort_role;
  v_requested public.mort_role;
  v_existing uuid;
  v_new_id uuid;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;
  if p_requested_role not in ('teen','adult') then
    return jsonb_build_object('ok', false, 'code', 'invalid_requested_role');
  end if;
  v_requested := p_requested_role::public.mort_role;

  select role into v_role from public.profiles where id = v_user;
  if v_role = v_requested then
    return jsonb_build_object('ok', false, 'code', 'already_has_role');
  end if;

  select id into v_existing from public.role_requests
  where user_id = v_user and status = 'pending' and requested_role = v_requested;
  if v_existing is not null then
    return jsonb_build_object('ok', true, 'id', v_existing, 'replayed', true);
  end if;

  insert into public.role_requests (user_id, requested_role)
  values (v_user, v_requested)
  returning id into v_new_id;

  insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
  values (v_user, 'role_request_submitted', 'role_request', v_new_id::text, null,
          jsonb_build_object('requested_role', v_requested));

  return jsonb_build_object('ok', true, 'id', v_new_id, 'replayed', false);
end;
$function$;

create or replace function public.submit_review_v1(p_application_id uuid, p_rating integer)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_assignment public.job_assignments%rowtype;
  v_subject uuid;
  v_existing public.reviews%rowtype;
  v_new_id uuid;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    return jsonb_build_object('ok', false, 'code', 'invalid_rating');
  end if;

  select * into v_assignment from public.job_assignments where application_id = p_application_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'assignment_not_found');
  end if;
  if v_assignment.teen_user_id <> v_user and v_assignment.adult_user_id <> v_user then
    return jsonb_build_object('ok', false, 'code', 'not_a_participant');
  end if;
  if v_assignment.status <> 'completed' then
    return jsonb_build_object('ok', false, 'code', 'job_not_completed');
  end if;
  v_subject := case when v_assignment.teen_user_id = v_user then v_assignment.adult_user_id else v_assignment.teen_user_id end;

  select * into v_existing from public.reviews
  where application_id = p_application_id and reviewer_id = v_user;
  if found then
    if v_existing.rating = p_rating then
      return jsonb_build_object('ok', true, 'id', v_existing.id, 'replayed', true);
    end if;
    return jsonb_build_object('ok', false, 'code', 'already_reviewed');
  end if;

  insert into public.reviews (application_id, job_id, reviewer_id, subject_id, rating)
  values (p_application_id, v_assignment.job_id, v_user, v_subject, p_rating)
  returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id, 'replayed', false);
end;
$function$;

create or replace function public.open_dispute_v1(p_assignment_id uuid, p_category text, p_description text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_assignment public.job_assignments%rowtype;
  v_new_id uuid;
  v_description text := btrim(coalesce(p_description, ''));
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;
  if p_category not in ('work_quality','nonpayment','no_show','safety','scope_change','other') then
    return jsonb_build_object('ok', false, 'code', 'invalid_category');
  end if;
  if char_length(v_description) < 10 or char_length(v_description) > 4000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_description_length');
  end if;

  select * into v_assignment from public.job_assignments where id = p_assignment_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'assignment_not_found');
  end if;
  if v_assignment.teen_user_id <> v_user and v_assignment.adult_user_id <> v_user then
    return jsonb_build_object('ok', false, 'code', 'not_a_participant');
  end if;

  if exists (
    select 1 from public.disputes
    where assignment_id = p_assignment_id and opened_by = v_user
      and status not in ('resolved','dismissed')
  ) then
    return jsonb_build_object('ok', false, 'code', 'dispute_already_open');
  end if;

  insert into public.disputes (assignment_id, opened_by, category, description)
  values (p_assignment_id, v_user, p_category, v_description)
  returning id into v_new_id;

  if v_assignment.status not in ('cancelled','disputed') then
    update public.job_assignments set status='disputed' where id=p_assignment_id;
  end if;

  insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
  values (v_user, 'dispute_opened', 'dispute', v_new_id::text, null,
          jsonb_build_object('assignment_id', p_assignment_id, 'category', p_category));

  return jsonb_build_object('ok', true, 'id', v_new_id, 'replayed', false);
end;
$function$;

create or replace function public.resolve_dispute_v1(p_dispute_id uuid, p_status text, p_resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_dispute public.disputes%rowtype;
begin
  if v_user is null or not private.has_staff_role(array['admin','moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'staff_required');
  end if;
  if p_status not in ('investigating','awaiting_evidence','resolved','dismissed') then
    return jsonb_build_object('ok', false, 'code', 'invalid_status');
  end if;

  select * into v_dispute from public.disputes where id = p_dispute_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'dispute_not_found');
  end if;
  if v_dispute.status in ('resolved','dismissed') then
    return jsonb_build_object('ok', false, 'code', 'dispute_already_closed');
  end if;

  update public.disputes
  set status = p_status,
      resolution = coalesce(nullif(btrim(p_resolution), ''), resolution),
      assigned_to = v_user,
      resolved_at = case when p_status in ('resolved','dismissed') then now() else resolved_at end,
      updated_at = now()
  where id = p_dispute_id;

  insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
  values (v_user, 'dispute_status_updated', 'dispute', p_dispute_id::text, p_resolution,
          jsonb_build_object('status', p_status));

  return jsonb_build_object('ok', true);
end;
$function$;

create or replace function public.submit_evidence_v1(
  p_storage_path text,
  p_content_type text,
  p_file_size_bytes bigint,
  p_assignment_id uuid default null,
  p_dispute_id uuid default null,
  p_visibility text default 'participants',
  p_sha256 text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_bucket text;
  v_new_id uuid;
  v_dispute public.disputes%rowtype;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;
  if p_visibility not in ('uploader','participants','staff_only') then
    return jsonb_build_object('ok', false, 'code', 'invalid_visibility');
  end if;
  if p_file_size_bytes is null or p_file_size_bytes < 1 or p_file_size_bytes > 26214400 then
    return jsonb_build_object('ok', false, 'code', 'invalid_file_size');
  end if;
  if (p_assignment_id is not null)::int + (p_dispute_id is not null)::int <> 1 then
    return jsonb_build_object('ok', false, 'code', 'exactly_one_context_required');
  end if;

  if p_assignment_id is not null then
    if not private.can_access_assignment(p_assignment_id) then
      return jsonb_build_object('ok', false, 'code', 'not_authorized');
    end if;
    v_bucket := 'job-evidence';
  else
    select * into v_dispute from public.disputes where id = p_dispute_id;
    if not found then
      return jsonb_build_object('ok', false, 'code', 'dispute_not_found');
    end if;
    if v_dispute.opened_by <> v_user and not private.can_access_assignment(v_dispute.assignment_id) then
      return jsonb_build_object('ok', false, 'code', 'not_authorized');
    end if;
    v_bucket := 'dispute-evidence';
  end if;

  if p_storage_path is null or p_storage_path !~ ('^' || v_user::text || '/') then
    return jsonb_build_object('ok', false, 'code', 'invalid_storage_path');
  end if;

  if exists (select 1 from public.evidence_files where storage_path = p_storage_path) then
    return jsonb_build_object('ok', false, 'code', 'storage_path_already_used');
  end if;

  insert into public.evidence_files (
    uploaded_by, assignment_id, dispute_id, storage_path, content_type, file_size_bytes, sha256, visibility
  ) values (
    v_user, p_assignment_id, p_dispute_id, p_storage_path, p_content_type, p_file_size_bytes, p_sha256, p_visibility
  ) returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id, 'bucket_id', v_bucket, 'replayed', false);
end;
$function$;

create policy mort_evidence_upload_owned_pending on storage.objects
for insert
to authenticated
with check (
  bucket_id in ('job-evidence','dispute-evidence')
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and exists (
    select 1 from public.evidence_files ef
    where ef.storage_path = objects.name
      and ef.uploaded_by = (select auth.uid())
  )
);

create policy mort_evidence_select_authorized on storage.objects
for select
to authenticated
using (
  bucket_id in ('job-evidence','dispute-evidence')
  and exists (
    select 1 from public.evidence_files ef
    where ef.storage_path = objects.name
      and (
        ef.uploaded_by = (select auth.uid())
        or (ef.visibility <> 'staff_only' and (
          (ef.assignment_id is not null and private.can_access_assignment(ef.assignment_id))
          or (ef.dispute_id is not null and exists(
            select 1 from public.disputes d
            where d.id = ef.dispute_id
              and (d.opened_by = (select auth.uid()) or private.can_access_assignment(d.assignment_id))
          ))
        ))
        or private.has_staff_role(array['admin','moderator']::public.mort_role[])
      )
  )
);

drop policy if exists evidence_select_authorized on public.evidence_files;

create policy evidence_select_authorized on public.evidence_files
for select
to authenticated
using (
  uploaded_by = (select auth.uid())
  or (
    visibility <> 'staff_only'
    and (
      (assignment_id is not null and private.can_access_assignment(assignment_id))
      or (dispute_id is not null and exists (
        select 1 from public.disputes d
        where d.id = dispute_id
          and (d.opened_by = (select auth.uid()) or private.can_access_assignment(d.assignment_id))
      ))
    )
  )
  or private.has_staff_role(array['admin','moderator']::public.mort_role[])
);