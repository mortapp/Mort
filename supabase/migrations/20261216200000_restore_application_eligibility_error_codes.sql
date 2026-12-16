-- Preserve the lifecycle-specific eligibility codes used by clients and QA.
-- Authorization, age, safety, verification, and consent checks are unchanged.
CREATE OR REPLACE FUNCTION public.get_job_application_eligibility(p_job_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_profile public.profiles%rowtype;
  v_job public.jobs%rowtype;
  v_release public.mort_release_control%rowtype;
  v_age integer;
  v_guardian_linked boolean;
  v_profile_found boolean := false;
  v_job_found boolean := false;
  v_release_found boolean := false;
  v_code text := 'eligible';
  v_message text := 'You can apply to this job.';
begin
  if auth.uid() is null then
    return jsonb_build_object('eligible', false, 'code', 'authentication_required', 'message', 'Sign in to apply.', 'guardian_required_for_this_job', false, 'guardian_linked', false);
  end if;
  select * into v_profile from public.profiles where id = auth.uid();
  v_profile_found := found;
  select * into v_job from public.jobs where id = p_job_id;
  v_job_found := found;
  select * into v_release from public.mort_release_control where is_primary;
  v_release_found := found;
  select exists (
    select 1 from public.guardian_links gl
    where coalesce(
        nullif(to_jsonb(gl)->>'teen_user_id', ''),
        nullif(to_jsonb(gl)->>'teen_id', '')
      ) = auth.uid()::text
      and gl.status::text = 'active'
      and nullif(to_jsonb(gl)->>'teen_consent_at', '') is not null
      and nullif(to_jsonb(gl)->>'guardian_consent_at', '') is not null
  ) into v_guardian_linked;
  if not v_profile_found or v_profile.role::text <> 'teen' or v_profile.account_status <> 'active' then
    v_code := 'active_teen_account_required'; v_message := 'An active teen account is required.';
  elsif not v_release_found or v_release.maintenance_mode then
    v_code := 'maintenance_mode_active'; v_message := 'The marketplace is temporarily unavailable.';
  elsif not v_release.public_marketplace_enabled then
    v_code := 'public_marketplace_disabled'; v_message := 'The marketplace is not accepting public applications yet.';
  elsif not v_job_found then
    v_code := 'job_not_open'; v_message := 'This job is not accepting applications.';
  elsif v_job.status::text in ('assigned', 'in_progress', 'proof_submitted') then
    v_code := 'job_already_assigned'; v_message := 'This job has already been assigned.';
  elsif v_job.status::text <> 'open' or not v_job.applications_open then
    v_code := 'job_not_open'; v_message := 'This job is no longer accepting applications.';
  elsif v_job.safety_review_status <> 'approved' or (v_job.expires_at is not null and v_job.expires_at <= now()) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif not exists (
    select 1 from public.profiles poster
    where poster.id = v_job.poster_id and poster.account_status = 'active'
  ) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif v_profile.date_of_birth is null then
    v_code := 'date_of_birth_required'; v_message := 'Complete age verification before applying.';
  else
    v_age := extract(year from age(current_date, v_profile.date_of_birth))::integer;
    if v_age < v_job.age_min or v_age > v_job.age_max then
      v_code := 'applicant_age_not_allowed'; v_message := 'Your age does not match this job’s requirements.';
    elsif not exists (
      select 1 from public.verification_cases vc
      where vc.user_id = auth.uid() and vc.verification_type = 'age'
        and vc.status::text = 'verified'
        and (vc.expires_at is null or vc.expires_at > now())
    ) then
      v_code := 'age_verification_required'; v_message := 'Complete age verification before applying.';
    elsif v_job.requires_guardian_approval and not v_guardian_linked then
      v_code := 'guardian_approval_required'; v_message := 'Link a guardian before applying to this job.';
    elsif exists (
      select 1 from public.user_blocks b
      where (b.blocker_id = auth.uid() and b.blocked_id = v_job.poster_id)
        or (b.blocker_id = v_job.poster_id and b.blocked_id = auth.uid())
    ) then
      v_code := 'interaction_unavailable'; v_message := 'This interaction is unavailable.';
    end if;
  end if;
  return jsonb_build_object(
    'eligible', v_code = 'eligible', 'code', v_code, 'message', v_message,
    'guardian_required_for_this_job', coalesce(v_job.requires_guardian_approval, false),
    'guardian_linked', v_guardian_linked,
    'verification_requirement', coalesce(v_job.verification_requirement, 'none'),
    'schedule_type', coalesce(v_job.schedule_type, 'flexible')
  );
end;
$function$;
