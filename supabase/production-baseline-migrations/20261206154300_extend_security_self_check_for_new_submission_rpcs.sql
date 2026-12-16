create or replace function public.mort_security_self_check()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
declare
  v_checks jsonb := '[]'::jsonb;
  v_count integer;
  v_pass boolean;
  v_user uuid := auth.uid();
begin
  if v_user is null or not private.has_staff_role(array['admin']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'admin_required');
  end if;

  select count(*) into v_count from public.jobs j
  where j.status = 'open'::public.mort_job_status
    and j.safety_review_status = 'approved'
    and not private.has_valid_identity_verification(j.poster_id);
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','no_open_jobs_from_unverified_posters','pass', v_count = 0, 'violation_count', v_count));

  select count(*) into v_count from public.team_hustles th
  where th.status = 'open' and th.review_status = 'approved'
    and not private.has_valid_identity_verification(th.poster_id);
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','no_open_hustles_from_unverified_posters','pass', v_count = 0, 'violation_count', v_count));

  select not exists(
    select 1 from pg_policies where schemaname='public' and tablename='profiles'
      and policyname='guardian_reads_linked_teen_profiles'
  ) into v_pass;
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','profiles_has_no_broad_guardian_policy','pass', v_pass));

  select count(*) = 1 into v_pass from pg_policies
  where schemaname='public' and tablename='profiles' and cmd='SELECT';
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','profiles_has_single_select_policy','pass', v_pass));

  select exists(
    select 1 from pg_policies where schemaname='public' and tablename='team_hustles'
      and policyname='team_hustles_select_scoped'
  ) into v_pass;
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','team_hustles_has_scoped_select_policy','pass', v_pass));

  select bool_and(pg_get_functiondef(p.oid) ilike '%has_valid_identity_verification%')
  into v_pass
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.prokind='f' and p.proname in (
    'save_job_draft_or_publish','mort_review_job','list_open_jobs_page',
    'get_job_application_eligibility','get_my_job_applications','get_released_job_location',
    'create_team_hustle_v1','admin_review_team_hustle_v1','join_team_hustle_v1','list_team_hustles_v1'
  );
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','verification_gate_functions_still_reference_the_check','pass', coalesce(v_pass,false)));

  select bool_and(pg_get_functiondef(p.oid) ilike '%has_staff_role%')
  into v_pass
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.prokind='f' and p.proname in ('mort_review_job','admin_review_team_hustle_v1','create_team_hustle_v1','list_team_hustles_v1','resolve_dispute_v1');
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','staff_gated_functions_use_has_staff_role','pass', coalesce(v_pass,false)));

  select not exists(
    select 1 from information_schema.column_privileges
    where table_schema='public' and table_name='team_hustles' and column_name='location_notes'
      and grantee='authenticated' and privilege_type='SELECT'
  ) into v_pass;
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','location_notes_not_directly_selectable_by_authenticated','pass', v_pass));

  select exists(
    select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='get_linked_teen_profile_v1' and p.prosecdef
  ) into v_pass;
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','guardian_safe_profile_rpc_exists','pass', v_pass));

  select bool_and(p.prosecdef) into v_pass
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.prokind='f' and p.proname in (
    'submit_role_request_v1','submit_review_v1','open_dispute_v1','resolve_dispute_v1','submit_evidence_v1'
  )
  having count(*) = 5;
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','submission_rpcs_exist_and_are_security_definer','pass', coalesce(v_pass,false)));

  select exists(
    select 1 from pg_policies
    where schemaname='public' and tablename='evidence_files' and policyname='evidence_select_authorized'
      and position('dispute_id' in qual) > 0 and position('opened_by' in qual) > 0
  ) into v_pass;
  v_checks := v_checks || jsonb_build_array(jsonb_build_object(
    'check','evidence_files_select_reaches_through_disputes','pass', v_pass));

  return jsonb_build_object(
    'ok', not exists(select 1 from jsonb_array_elements(v_checks) c where (c->>'pass')::boolean is distinct from true),
    'checked_at', now(),
    'checks', v_checks
  );
end;
$function$;