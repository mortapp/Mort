-- Adult identity verification gate (ported from QA-tested migrations
-- add_adult_identity_verification_gate + adult_verification_gate_followup_discovery_fix_and_rls).
-- Production functions are patched in place with exact-match anchors; any drift aborts the whole migration.

-- 1) Shared helper
CREATE OR REPLACE FUNCTION private.has_valid_identity_verification(p_user_id uuid DEFAULT NULL::uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from public.verification_cases vc
    where vc.user_id = coalesce(p_user_id, (select auth.uid()))
      and vc.verification_type = 'identity'
      and vc.status = 'verified'::public.mort_verification_status
      and (vc.expires_at is null or vc.expires_at > now())
  );
$function$;

REVOKE ALL ON FUNCTION private.has_valid_identity_verification(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.has_valid_identity_verification(uuid) TO authenticated, service_role;

-- 2) Patch helper: replace an anchor that must occur exactly once
CREATE FUNCTION pg_temp.patch_once(p_def text, p_anchor text, p_repl text, p_label text)
RETURNS text LANGUAGE plpgsql AS $p$
declare v_n integer;
begin
  v_n := array_length(string_to_array(p_def, p_anchor), 1) - 1;
  if v_n is distinct from 1 then
    raise exception 'Anchor % matched % times (expected 1); aborting', p_label, v_n;
  end if;
  return replace(p_def, p_anchor, p_repl);
end $p$;

CREATE FUNCTION pg_temp.fn_def(p_name text) RETURNS text LANGUAGE plpgsql AS $p$
declare v_oid oid; v_n integer;
begin
  select count(*), max(p.oid) into v_n, v_oid
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname = p_name;
  if v_n <> 1 then raise exception 'Function % found % times (expected 1)', p_name, v_n; end if;
  return pg_get_functiondef(v_oid);
end $p$;

DO $mig$
declare
  v text;
begin
  -- save_job_draft_or_publish: block publishing without valid identity
  v := pg_temp.fn_def('save_job_draft_or_publish');
  v := pg_temp.patch_once(v,
$a$  if p_client_request_id is null or jsonb_typeof(v_payload) <> 'object' then$a$,
$r$  if p_publish and not private.has_valid_identity_verification(v_user) then
    return jsonb_build_object('ok', false, 'code', 'identity_verification_required');
  end if;
  if p_client_request_id is null or jsonb_typeof(v_payload) <> 'object' then$r$,
    'A1');
  execute v;

  -- mort_review_job: moderator cannot approve an unverified poster's job
  v := pg_temp.fn_def('mort_review_job');
  v := pg_temp.patch_once(v,
$a$  perform set_config('mort.job_action',case when p_approve then 'moderator_approved'$a$,
$r$  if p_approve and not private.has_valid_identity_verification(v_job.poster_id) then
    raise exception 'Poster identity verification must be completed before approval';
  end if;
  perform set_config('mort.job_action',case when p_approve then 'moderator_approved'$r$,
    'A2');
  execute v;

  -- list_open_jobs_page: gate discovery + fix the 116-argument jsonb_build_object (limit is 100)
  v := pg_temp.fn_def('list_open_jobs_page');
  v := pg_temp.patch_once(v,
$a$    where p.account_status = 'active'
      and j.status = 'open'::public.mort_job_status$a$,
$r$    where p.account_status = 'active'
      and private.has_valid_identity_verification(p.id)
      and j.status = 'open'::public.mort_job_status$r$,
    'A3a');
  v := pg_temp.patch_once(v,
$a$      'experience_level', v_job.experience_level,
      'estimated_duration_minutes', v_job.estimated_duration_minutes,$a$,
$r$      'experience_level', v_job.experience_level
    ) || jsonb_build_object(
      'estimated_duration_minutes', v_job.estimated_duration_minutes,$r$,
    'A3b');
  execute v;

  -- get_job_application_eligibility: teens cannot apply to unverified posters' jobs
  v := pg_temp.fn_def('get_job_application_eligibility');
  v := pg_temp.patch_once(v,
$a$  elsif not v_poster_active then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif exists ($a$,
$r$  elsif not v_poster_active then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif not private.has_valid_identity_verification(v_job.poster_id) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif exists ($r$,
    'A4');
  execute v;

  -- get_my_job_applications: posters see applications only while identity is valid
  v := pg_temp.fn_def('get_my_job_applications');
  v := pg_temp.patch_once(v,
$a$ja.applicant_id=v_user or j.poster_id=v_user or exists ($a$,
$r$ja.applicant_id=v_user or (j.poster_id=v_user and private.has_valid_identity_verification(v_user)) or exists ($r$,
    'A5');
  execute v;

  -- get_released_job_location: re-check identity validity on every poster read
  v := pg_temp.fn_def('get_released_job_location');
  v := pg_temp.patch_once(v,
$a$  if v_job.poster_id = v_user_id then
    v_allowed := true;$a$,
$r$  if v_job.poster_id = v_user_id then
    if not private.has_valid_identity_verification(v_user_id) then
      return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
    end if;
    v_allowed := true;$r$,
    'A6');
  execute v;
end $mig$;

DROP FUNCTION pg_temp.patch_once(text, text, text, text);
DROP FUNCTION pg_temp.fn_def(text);

-- 3) jobs_select_visible: explicit poster-verification check (defense in depth)
DROP POLICY IF EXISTS jobs_select_visible ON public.jobs;
CREATE POLICY jobs_select_visible ON public.jobs
  FOR SELECT TO authenticated
  USING (
    poster_id = (SELECT auth.uid())
    OR private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
    OR (
      status = 'open'::public.mort_job_status
      AND safety_review_status = 'approved'
      AND private.is_active_user()
      AND private.has_valid_identity_verification(poster_id)
      AND EXISTS (
        SELECT 1 FROM public.profiles poster
        WHERE poster.id = jobs.poster_id AND poster.account_status = 'active'
      )
    )
  );
