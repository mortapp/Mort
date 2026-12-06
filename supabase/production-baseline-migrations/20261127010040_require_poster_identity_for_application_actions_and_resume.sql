do $mig$
declare
  v_def text;
  v_new text;
  v_old constant text := $o$select * into v_job from public.jobs where id = v_app.job_id;$o$;
  v_add constant text := $a$select * into v_job from public.jobs where id = v_app.job_id;
  if v_job.poster_id = v_user and not private.has_valid_identity_verification(v_user) then
    return jsonb_build_object('ok', false, 'code', 'identity_verification_required');
  end if;$a$;
  v_old2 constant text := $o$if v_job.safety_review_status<>'approved' or v_job.status<>'paused'::public.mort_job_status then$o$;
  v_add2 constant text := $a$if not private.has_valid_identity_verification(v_user) then
      return jsonb_build_object('ok',false,'code','identity_verification_required');
    end if;
    if v_job.safety_review_status<>'approved' or v_job.status<>'paused'::public.mort_job_status then$a$;
begin
  -- update_my_job_application_status_v3
  v_def := pg_get_functiondef('public.update_my_job_application_status_v3(uuid,text,uuid,timestamptz)'::regprocedure);
  if (length(v_def) - length(replace(v_def, v_old, ''))) <> length(v_old) then
    raise exception 'v3 anchor not found exactly once';
  end if;
  v_new := replace(v_def, v_old, v_add);
  execute v_new;

  -- manage_job_v2
  v_def := pg_get_functiondef('public.manage_job_v2(uuid,text,text,uuid,timestamptz)'::regprocedure);
  if (length(v_def) - length(replace(v_def, v_old2, ''))) <> length(v_old2) then
    raise exception 'manage_job_v2 anchor not found exactly once';
  end if;
  v_new := replace(v_def, v_old2, v_add2);
  execute v_new;
end
$mig$;
