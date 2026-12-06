-- 1. Shared helper, same style as private.is_active_user() / private.current_role()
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

-- 2. Gate job publication: unverified adults can still save drafts, but cannot publish
CREATE OR REPLACE FUNCTION public.save_job_draft_or_publish(p_job_id uuid, p_client_request_id uuid, p_payload jsonb, p_publish boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_existing public.jobs%rowtype;
  v_job public.jobs%rowtype;
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb);
  v_category text := v_payload->>'category';
  v_title text := btrim(coalesce(v_payload->>'title', ''));
  v_description text := btrim(coalesce(v_payload->>'description', ''));
  v_city text := nullif(btrim(coalesce(v_payload->>'city', '')), '');
  v_region text := nullif(upper(btrim(coalesce(v_payload->>'state', ''))), '');
  v_amount_cents integer := nullif(v_payload->>'adult_job_amount_cents', '')::integer;
  v_min_age integer := coalesce(nullif(v_payload->>'teen_min_age', '')::integer, 13);
  v_max_age integer := coalesce(nullif(v_payload->>'teen_max_age', '')::integer, 17);
  v_schedule text := coalesce(nullif(v_payload->>'schedule_type', ''), 'flexible');
  v_payment_type text := coalesce(nullif(v_payload->>'payment_type', ''), 'fixed');
  v_hash text;
  v_response jsonb;
  v_inserted integer;
  v_state public.mort_job_status;
  v_public_enabled boolean;
  v_maintenance boolean;
begin
  if v_user is null or not private.is_active_user() or private.current_role() <> 'adult'::public.mort_role then
    return jsonb_build_object('ok', false, 'code', 'active_adult_account_required');
  end if;
  if p_publish and not private.has_valid_identity_verification(v_user) then
    return jsonb_build_object('ok', false, 'code', 'identity_verification_required');
  end if;
  if p_client_request_id is null or jsonb_typeof(v_payload) <> 'object' then
    return jsonb_build_object('ok', false, 'code', 'job_save_request_invalid');
  end if;
  if v_category not in ('yard_work','pet_care','tutoring','household_help','moving_help','tech_help','other') then
    return jsonb_build_object('ok', false, 'code', 'job_category_invalid', 'field', 'category');
  end if;
  if char_length(v_title) > 120 or char_length(v_description) > 5000 then
    return jsonb_build_object('ok', false, 'code', 'job_content_too_long');
  end if;
  if v_amount_cents is not null and (v_amount_cents < 0 or v_amount_cents > 1000000) then
    return jsonb_build_object('ok', false, 'code', 'job_amount_invalid', 'field', 'adult_job_amount_cents');
  end if;
  if v_min_age < 13 or v_min_age > 17 or v_max_age < v_min_age or v_max_age > 17 then
    return jsonb_build_object('ok', false, 'code', 'job_age_range_invalid');
  end if;
  if v_schedule not in ('flexible','exact') or v_payment_type not in ('fixed','hourly') then
    return jsonb_build_object('ok', false, 'code', 'job_schedule_or_payment_invalid');
  end if;
  if p_publish and (char_length(v_title) < 5 or char_length(v_description) < 20
      or coalesce(v_amount_cents,0) <= 0 or v_city is null or v_region is null) then
    return jsonb_build_object('ok', false, 'code', 'job_publication_fields_required');
  end if;
  if p_publish then
    select public_marketplace_enabled, maintenance_mode into v_public_enabled, v_maintenance
    from public.mort_release_control where is_primary;
    if not coalesce(v_public_enabled, false) or coalesce(v_maintenance, true) then
      return jsonb_build_object('ok', false, 'code', 'marketplace_unavailable');
    end if;
  end if;

  select * into v_existing from public.jobs where id = p_job_id for update;
  if p_job_id is not null and (not found or v_existing.poster_id <> v_user) then
    return jsonb_build_object('ok', false, 'code', 'job_not_available');
  end if;
  if p_job_id is not null and v_existing.status not in ('draft'::public.mort_job_status,'under_review'::public.mort_job_status,'open'::public.mort_job_status,'paused'::public.mort_job_status) then
    return jsonb_build_object('ok', false, 'code', 'job_cannot_be_edited_in_current_state');
  end if;
  if p_job_id is not null and exists (select 1 from public.job_applications ja where ja.job_id=p_job_id) then
    return jsonb_build_object('ok', false, 'code', 'job_has_applications');
  end if;
  if p_job_id is not null and not p_publish and v_existing.status in ('open'::public.mort_job_status,'paused'::public.mort_job_status) then
    return jsonb_build_object('ok', false, 'code', 'published_job_must_resubmit_for_review');
  end if;

  v_hash := md5(coalesce(p_job_id::text,'new') || '|' || v_payload::text || '|' || p_publish::text);
  select response into v_response from private.mort_job_mutation_requests
  where user_id=v_user and client_request_id=p_client_request_id;
  if found then
    if (select request_hash from private.mort_job_mutation_requests where user_id=v_user and client_request_id=p_client_request_id) <> v_hash then
      return jsonb_build_object('ok', false, 'code', 'idempotency_key_reused');
    end if;
    if v_response is not null then return v_response || jsonb_build_object('replayed', true); end if;
  else
    insert into private.mort_job_mutation_requests(user_id,client_request_id,operation,request_hash)
    values(v_user,p_client_request_id,'save_job',v_hash) on conflict do nothing;
    get diagnostics v_inserted = row_count;
    if v_inserted = 0 then
      select request_hash,response into v_hash,v_response from private.mort_job_mutation_requests
      where user_id=v_user and client_request_id=p_client_request_id for update;
      if v_response is not null then return v_response || jsonb_build_object('replayed', true); end if;
      return jsonb_build_object('ok', false, 'code', 'job_save_in_progress');
    end if;
  end if;

  v_state := case when p_publish then 'under_review'::public.mort_job_status else 'draft'::public.mort_job_status end;
  perform set_config('mort.job_action', case when p_publish then 'submitted_for_review' else 'saved_draft' end, true);
  insert into public.jobs (
    id,poster_id,title,summary,description,category,status,pay_type,pay_amount,
    estimated_minutes,estimated_duration_minutes,city,region,location_text,location_notes,exact_address,
    age_min,age_max,teen_min_age,teen_max_age,remote_allowed,starts_at,ends_at,safety_review_status,
    published_at,adult_job_amount_cents,pay_amount_cents,schedule_type,payment_type,payment_method,
    payment_timing,verification_requirement,work_environment,location_type,experience_level,
    workers_needed,skills_needed,physical_requirements,equipment_provided,equipment_worker_brings,
    special_instructions,safety_notes,proof_expected,adult_supervision_present,tip_allowed,
    applications_open,deadline_at,expires_at,recurring,recurrence_rule,timezone,urgency,
    neighborhood,zip_code,travel_radius_miles,acceptable_transportation_methods,
    transportation_considerations,requires_guardian_approval,quick_accept_eligible
  ) values (
    coalesce(p_job_id,gen_random_uuid()),v_user,v_title,nullif(btrim(v_payload->>'summary'),''),v_description,
    v_category,v_state,v_payment_type,coalesce(v_amount_cents,0)::numeric/100,
    nullif(v_payload->>'estimated_duration_minutes','')::integer,
    nullif(v_payload->>'estimated_duration_minutes','')::integer,v_city,v_region,
    nullif(btrim(v_payload->>'location_text'),''),null,null,
    v_min_age,v_max_age,v_min_age,v_max_age,false,
    nullif(v_payload->>'starts_at','')::timestamptz,nullif(v_payload->>'ends_at','')::timestamptz,
    'pending',null,v_amount_cents,v_amount_cents,v_schedule,v_payment_type,
    coalesce(nullif(v_payload->>'payment_method',''),'flexible'),
    coalesce(nullif(v_payload->>'payment_timing',''),'after_completion'),
    coalesce(nullif(v_payload->>'verification_requirement',''),'none'),
    coalesce(nullif(v_payload->>'work_environment',''),'unspecified'),
    coalesce(nullif(v_payload->>'location_type',''),'unspecified'),
    coalesce(nullif(v_payload->>'experience_level',''),'any'),
    coalesce(nullif(v_payload->>'workers_needed','')::integer,1),
    case when jsonb_typeof(v_payload->'skills_needed')='array' then array(select jsonb_array_elements_text(v_payload->'skills_needed')) else '{}'::text[] end,
    case when jsonb_typeof(v_payload->'physical_requirements')='array' then array(select jsonb_array_elements_text(v_payload->'physical_requirements')) else '{}'::text[] end,
    nullif(btrim(v_payload->>'equipment_provided'),''),nullif(btrim(v_payload->>'equipment_worker_brings'),''),
    nullif(btrim(v_payload->>'special_instructions'),''),nullif(btrim(v_payload->>'safety_notes'),''),
    coalesce((v_payload->>'proof_expected')::boolean,false),
    coalesce((v_payload->>'adult_supervision_present')::boolean,false),
    coalesce((v_payload->>'tip_allowed')::boolean,false),false,
    nullif(v_payload->>'deadline_at','')::timestamptz,
    nullif(v_payload->>'deadline_at','')::timestamptz,
    coalesce((v_payload->>'recurring')::boolean,false),nullif(btrim(v_payload->>'recurrence_rule'),''),
    coalesce(nullif(v_payload->>'timezone',''),'America/Indiana/Indianapolis'),
    coalesce(nullif(v_payload->>'urgency',''),'normal'),
    nullif(btrim(v_payload->>'neighborhood'),''),nullif(btrim(v_payload->>'zip_code'),''),
    nullif(v_payload->>'travel_radius_miles','')::integer,
    case when jsonb_typeof(v_payload->'acceptable_transportation_methods')='array' then array(select jsonb_array_elements_text(v_payload->'acceptable_transportation_methods')) else array['walking','bicycle','car','public_transit','rideshare','other']::text[] end,
    nullif(btrim(v_payload->>'transportation_considerations'),''),
    coalesce((v_payload->>'requires_guardian_approval')::boolean,false),false
  ) on conflict (id) do update set
    title=excluded.title,summary=excluded.summary,description=excluded.description,category=excluded.category,
    status=excluded.status,pay_type=excluded.pay_type,pay_amount=excluded.pay_amount,
    estimated_minutes=excluded.estimated_minutes,estimated_duration_minutes=excluded.estimated_duration_minutes,
    city=excluded.city,region=excluded.region,location_text=excluded.location_text,location_notes=null,exact_address=null,
    age_min=excluded.age_min,age_max=excluded.age_max,teen_min_age=excluded.teen_min_age,teen_max_age=excluded.teen_max_age,
    remote_allowed=excluded.remote_allowed,starts_at=excluded.starts_at,ends_at=excluded.ends_at,
    safety_review_status='pending',published_at=null,adult_job_amount_cents=excluded.adult_job_amount_cents,
    pay_amount_cents=excluded.pay_amount_cents,schedule_type=excluded.schedule_type,payment_type=excluded.payment_type,
    payment_method=excluded.payment_method,payment_timing=excluded.payment_timing,
    verification_requirement=excluded.verification_requirement,work_environment=excluded.work_environment,
    location_type=excluded.location_type,experience_level=excluded.experience_level,workers_needed=excluded.workers_needed,
    skills_needed=excluded.skills_needed,physical_requirements=excluded.physical_requirements,
    equipment_provided=excluded.equipment_provided,equipment_worker_brings=excluded.equipment_worker_brings,
    special_instructions=excluded.special_instructions,safety_notes=excluded.safety_notes,proof_expected=excluded.proof_expected,
    adult_supervision_present=excluded.adult_supervision_present,tip_allowed=excluded.tip_allowed,
    applications_open=false,deadline_at=excluded.deadline_at,expires_at=excluded.expires_at,
    recurring=excluded.recurring,recurrence_rule=excluded.recurrence_rule,timezone=excluded.timezone,
    urgency=excluded.urgency,neighborhood=excluded.neighborhood,zip_code=excluded.zip_code,
    travel_radius_miles=excluded.travel_radius_miles,acceptable_transportation_methods=excluded.acceptable_transportation_methods,
    transportation_considerations=excluded.transportation_considerations,
    requires_guardian_approval=excluded.requires_guardian_approval,quick_accept_eligible=false
  where public.jobs.poster_id=v_user
  returning * into v_job;
  if not found then
    delete from private.mort_job_mutation_requests where user_id=v_user and client_request_id=p_client_request_id;
    return jsonb_build_object('ok', false, 'code', 'job_not_available');
  end if;

  v_response := jsonb_build_object('ok',true,'job',to_jsonb(v_job)-'exact_address','publication_state',case when p_publish then 'pending_review' else 'draft' end,'replayed',false);
  update private.mort_job_mutation_requests set response=v_response
  where user_id=v_user and client_request_id=p_client_request_id;
  return v_response;
end;
$function$;

-- 3. Gate moderator approval: defense-in-depth so an unverified poster's job can't go live even by mistake
CREATE OR REPLACE FUNCTION public.mort_review_job(p_job_id uuid, p_approve boolean, p_reason text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_job public.jobs%rowtype;
begin
  if v_user is null or not private.has_staff_role(array['admin','moderator']::public.mort_role[]) then
    raise exception 'Authorized moderation role required';
  end if;
  select * into v_job from public.jobs where id=p_job_id for update;
  if not found or v_job.status<>'under_review'::public.mort_job_status
      or v_job.safety_review_status not in ('pending','flagged') then
    raise exception 'Job is not awaiting safety review';
  end if;
  if p_approve and not private.has_valid_identity_verification(v_job.poster_id) then
    raise exception 'Poster identity verification must be completed before approval';
  end if;
  perform set_config('mort.job_action',case when p_approve then 'moderator_approved' else 'moderator_rejected' end,true);
  if p_approve then
    update public.jobs set safety_review_status='approved',
      status='open'::public.mort_job_status,applications_open=true,
      published_at=now(),updated_at=now()
    where id=p_job_id;
  else
    update public.jobs set safety_review_status='rejected',
      status='under_review'::public.mort_job_status,applications_open=false,updated_at=now()
    where id=p_job_id;
  end if;
  insert into public.admin_audit_log(actor_id,action,target_type,target_id,reason,metadata)
  values(v_user,case when p_approve then 'job_approved' else 'job_rejected' end,
    'job',p_job_id::text,nullif(btrim(p_reason),''),
    jsonb_build_object('previous_status',v_job.status,'approved',p_approve));
  return p_job_id;
end;
$function$;

-- 4. Gate teen-facing discovery: unverified posters' jobs no longer appear in the feed at all
CREATE OR REPLACE FUNCTION public.list_open_jobs_page(p_keyword text DEFAULT ''::text, p_category text DEFAULT NULL::text, p_minimum_pay_cents integer DEFAULT NULL::integer, p_payment_type text DEFAULT NULL::text, p_schedule_type text DEFAULT NULL::text, p_verification_requirement text DEFAULT NULL::text, p_requires_guardian_approval boolean DEFAULT NULL::boolean, p_work_environment text DEFAULT NULL::text, p_city text DEFAULT NULL::text, p_state text DEFAULT NULL::text, p_transportation_methods text[] DEFAULT NULL::text[], p_sort text DEFAULT 'newest'::text, p_cursor_value text DEFAULT NULL::text, p_cursor_id uuid DEFAULT NULL::uuid, p_limit integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_profile public.profiles%rowtype;
  v_release public.mort_release_control%rowtype;
  v_job record;
  v_items jsonb := '[]'::jsonb;
  v_cursor jsonb;
  v_has_more boolean := false;
  v_count integer := 0;
  v_limit integer := greatest(1, least(coalesce(p_limit, 20), 50));
  v_age integer;
  v_cursor_time timestamptz;
  v_cursor_pay numeric;
  v_keyword text := lower(btrim(coalesce(p_keyword, '')));
  v_category text := nullif(lower(replace(btrim(coalesce(p_category, '')), ' ', '_')), '');
begin
  p_sort := coalesce(p_sort, 'newest');
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select * into v_profile from public.profiles where id = auth.uid();
  if not found or v_profile.role <> 'teen'::public.mort_role or v_profile.account_status <> 'active' then
    return jsonb_build_object('ok', false, 'code', 'active_teen_account_required');
  end if;
  select * into v_release from public.mort_release_control where is_primary;
  if not found or v_release.maintenance_mode then
    return jsonb_build_object('ok', false, 'code', 'maintenance_mode_active');
  end if;
  if not v_release.public_marketplace_enabled then
    return jsonb_build_object('ok', false, 'code', 'public_marketplace_disabled');
  end if;
  if coalesce(p_sort, 'newest') not in ('newest', 'highest_pay', 'soonest_start') then
    return jsonb_build_object('ok', false, 'code', 'invalid_job_sort');
  end if;
  if p_cursor_value is not null and p_cursor_id is not null then
    if p_sort in ('newest', 'soonest_start') then
      begin
        v_cursor_time := p_cursor_value::timestamptz;
      exception when others then
        return jsonb_build_object('ok', false, 'code', 'invalid_job_cursor');
      end;
    else
      begin
        v_cursor_pay := p_cursor_value::numeric;
      exception when others then
        return jsonb_build_object('ok', false, 'code', 'invalid_job_cursor');
      end;
    end if;
  end if;
  if v_profile.date_of_birth is not null then
    v_age := extract(year from age(current_date, v_profile.date_of_birth))::integer;
  end if;

  for v_job in
    select j.*,
      p.display_name as poster_display_name,
      p.avatar_path as poster_avatar_path,
      case when exists (
        select 1 from public.verification_cases vc
        where vc.user_id = p.id and vc.verification_type = 'identity'
          and vc.status = 'verified'::public.mort_verification_status
          and (vc.expires_at is null or vc.expires_at > now())
      ) then 'approved' else 'pending' end as poster_verification_status,
      coalesce(j.published_at, j.created_at) as feed_published_at,
      coalesce(j.starts_at, 'infinity'::timestamptz) as feed_start_at
    from public.jobs j
    join public.profiles p on p.id = j.poster_id
    where p.account_status = 'active'
      and private.has_valid_identity_verification(p.id)
      and j.status = 'open'::public.mort_job_status
      and j.safety_review_status = 'approved'
      and j.applications_open
      and (j.expires_at is null or j.expires_at > now())
      and (v_age is null or (j.age_min <= v_age and j.age_max >= v_age))
      and (v_keyword = '' or lower(j.title || ' ' || j.description || ' ' || coalesce(j.summary, '')) like '%' || v_keyword || '%')
      and (v_category is null or j.category = v_category)
      and (p_minimum_pay_cents is null or round(j.pay_amount * 100)::integer >= p_minimum_pay_cents)
      and (p_payment_type is null or p_payment_type in ('any', '') or j.pay_type = p_payment_type)
      and (p_schedule_type is null or p_schedule_type in ('any', '') or j.schedule_type = p_schedule_type)
      and (p_requires_guardian_approval is null or j.requires_guardian_approval = p_requires_guardian_approval)
      and (p_work_environment is null or p_work_environment in ('any', '') or j.work_environment = p_work_environment)
      and (p_city is null or btrim(p_city) = '' or lower(j.city) = lower(btrim(p_city)))
      and (p_state is null or btrim(p_state) = '' or lower(j.region) = lower(btrim(p_state)))
      and (p_transportation_methods is null or cardinality(p_transportation_methods) = 0
        or j.acceptable_transportation_methods && p_transportation_methods)
      and (p_verification_requirement is null or p_verification_requirement in ('any', '')
        or (p_verification_requirement = 'required' and exists (
          select 1 from public.verification_cases vc
          where vc.user_id = p.id and vc.verification_type = 'identity'
            and vc.status = 'verified'::public.mort_verification_status
            and (vc.expires_at is null or vc.expires_at > now())
        )))
      and (p_cursor_id is null or p_cursor_value is null
        or (p_sort = 'newest' and (
          coalesce(j.published_at, j.created_at) < v_cursor_time
          or (coalesce(j.published_at, j.created_at) = v_cursor_time and j.id > p_cursor_id)
        ))
        or (p_sort = 'soonest_start' and (
          coalesce(j.starts_at, 'infinity'::timestamptz) > v_cursor_time
          or (coalesce(j.starts_at, 'infinity'::timestamptz) = v_cursor_time and j.id > p_cursor_id)
        ))
        or (p_sort = 'highest_pay' and (
          j.pay_amount < v_cursor_pay
          or (j.pay_amount = v_cursor_pay and j.id > p_cursor_id)
        )))
    order by
      case when p_sort = 'newest' then coalesce(j.published_at, j.created_at) end desc nulls last,
      case when p_sort = 'highest_pay' then j.pay_amount end desc nulls last,
      case when p_sort = 'soonest_start' then coalesce(j.starts_at, 'infinity'::timestamptz) end asc nulls last,
      j.id asc
    limit v_limit + 1
  loop
    if v_count >= v_limit then
      v_has_more := true;
      exit;
    end if;
    v_count := v_count + 1;
    v_cursor := jsonb_build_object(
      'value', case p_sort
        when 'highest_pay' then v_job.pay_amount::text
        when 'soonest_start' then v_job.feed_start_at::text
        else v_job.feed_published_at::text
      end,
      'id', v_job.id
    );
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'id', v_job.id,
      'poster_id', v_job.poster_id,
      'title', v_job.title,
      'summary', v_job.summary,
      'description', v_job.description,
      'category', v_job.category,
      'location_text', case when v_job.remote_allowed then 'Remote' else concat_ws(', ', v_job.city, v_job.region) end,
      'city', v_job.city,
      'state', v_job.region,
      'status', v_job.status::text,
      'requires_guardian_approval', v_job.requires_guardian_approval,
      'adult_job_amount_cents', round(v_job.pay_amount * 100)::integer,
      'mort_service_fee_cents', v_job.mort_service_fee_cents,
      'pay_amount_cents', round(v_job.pay_amount * 100)::integer,
      'pay_label', null,
      'starts_at', v_job.starts_at,
      'ends_at', v_job.ends_at,
      'deadline_at', v_job.deadline_at,
      'expires_at', v_job.expires_at,
      'published_at', v_job.published_at,
      'updated_at', v_job.updated_at,
      'profiles', jsonb_build_object(
        'display_name', v_job.poster_display_name,
        'verification_status', v_job.poster_verification_status,
        'avatar_path', v_job.poster_avatar_path
      ),
      'schedule_type', v_job.schedule_type,
      'payment_type', v_job.pay_type,
      'payment_method', v_job.payment_method,
      'payment_timing', v_job.payment_timing,
      'verification_requirement', v_job.verification_requirement,
      'work_environment', v_job.work_environment,
      'location_type', v_job.location_type,
      'experience_level', v_job.experience_level,
      'estimated_duration_minutes', v_job.estimated_duration_minutes,
      'workers_needed', v_job.workers_needed,
      'skills_needed', to_jsonb(v_job.skills_needed),
      'physical_requirements', to_jsonb(v_job.physical_requirements),
      'equipment_provided', v_job.equipment_provided,
      'equipment_worker_brings', v_job.equipment_worker_brings,
      'special_instructions', v_job.special_instructions,
      'safety_notes', v_job.safety_notes,
      'proof_expected', v_job.proof_expected,
      'adult_supervision_present', v_job.adult_supervision_present,
      'tip_allowed', v_job.tip_allowed,
      'applications_open', v_job.applications_open,
      'is_test', false,
      'recurring', v_job.recurring,
      'recurrence_rule', v_job.recurrence_rule,
      'timezone', v_job.timezone,
      'urgency', v_job.urgency,
      'neighborhood', null,
      'zip_code', null,
      'travel_radius_miles', null,
      'acceptable_transportation_methods', to_jsonb(v_job.acceptable_transportation_methods),
      'transportation_considerations', null,
      'teen_min_age', v_job.age_min,
      'teen_max_age', v_job.age_max,
      'distance_status', 'unavailable',
      'transportation_match', null,
      'match_explanation', null,
      'quick_accept_eligible', v_job.quick_accept_eligible
    ));
  end loop;

  return jsonb_build_object(
    'ok', true,
    'items', v_items,
    'has_more', v_has_more,
    'next_cursor', case when v_has_more then v_cursor else null end
  );
end;
$function$;

-- 5. Gate application eligibility: teens can't apply to a job whose poster isn't currently verified
CREATE OR REPLACE FUNCTION public.get_job_application_eligibility(p_job_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_profile public.profiles%rowtype;
  v_job public.jobs%rowtype;
  v_release public.mort_release_control%rowtype;
  v_age integer;
  v_now timestamptz;
  v_guardian_linked boolean;
  v_poster_active boolean := false;
  v_profile_found boolean := false;
  v_job_found boolean := false;
  v_release_found boolean := false;
  v_code text := 'eligible';
  v_message text := 'You can apply to this job.';
begin
  if auth.uid() is null then
    return jsonb_build_object('eligible', false, 'code', 'authentication_required', 'message', 'Sign in to apply.', 'guardian_required_for_this_job', false, 'guardian_linked', false);
  end if;
  select * into v_profile from public.profiles profile where profile.id = auth.uid() for share;
  v_profile_found := found;
  select * into v_job from public.jobs job where job.id = p_job_id for share;
  v_job_found := found;
  if v_job_found then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        least(auth.uid(), v_job.poster_id)::text || ':' || greatest(auth.uid(), v_job.poster_id)::text,
        0
      )
    );
    select (poster.account_status = 'active') into v_poster_active
    from public.profiles poster
    where poster.id = v_job.poster_id
    for share;
    v_poster_active := coalesce(v_poster_active, false);
  end if;
  select * into v_release from public.mort_release_control release where release.is_primary for share;
  v_release_found := found;
  perform gl.id
  from public.guardian_links gl
  join public.profiles guardian_profile on guardian_profile.id = gl.guardian_user_id
  join auth.users guardian_auth on guardian_auth.id = gl.guardian_user_id
  where gl.teen_user_id = auth.uid()
    and gl.status = 'active'
    and gl.teen_consent_at is not null
    and gl.guardian_consent_at is not null
    and guardian_profile.role = 'guardian'::public.mort_role
    and guardian_profile.account_status = 'active'
    and guardian_profile.date_of_birth is not null
    and guardian_auth.email_confirmed_at is not null
  for share of gl, guardian_profile, guardian_auth;
  perform verification.id
  from public.verification_cases verification
  where verification.user_id = auth.uid()
    and verification.verification_type = 'age'
    and verification.status = 'verified'::public.mort_verification_status
  for share;
  v_now := clock_timestamp();
  select exists (
    select 1
    from public.guardian_links gl
    join public.profiles guardian_profile on guardian_profile.id = gl.guardian_user_id
    join auth.users guardian_auth on guardian_auth.id = gl.guardian_user_id
    where gl.teen_user_id = auth.uid()
      and gl.status = 'active'
      and gl.teen_consent_at is not null
      and gl.guardian_consent_at is not null
      and guardian_profile.role = 'guardian'::public.mort_role
      and guardian_profile.account_status = 'active'
      and guardian_profile.date_of_birth is not null
      and extract(year from age(v_now::date, guardian_profile.date_of_birth)) >= 18
      and guardian_auth.email_confirmed_at is not null
  ) into v_guardian_linked;
  v_guardian_linked := coalesce(v_guardian_linked, false);
  if not v_profile_found or v_profile.role <> 'teen'::public.mort_role or v_profile.account_status <> 'active' then
    v_code := 'active_teen_account_required'; v_message := 'An active teen account is required.';
  elsif not v_release_found or v_release.maintenance_mode then
    v_code := 'maintenance_mode_active'; v_message := 'The marketplace is temporarily unavailable.';
  elsif not v_release.public_marketplace_enabled then
    v_code := 'public_marketplace_disabled'; v_message := 'The marketplace is not accepting public applications yet.';
  elsif not v_job_found or v_job.status <> 'open'::public.mort_job_status or v_job.safety_review_status <> 'approved' or not v_job.applications_open or (v_job.expires_at is not null and v_job.expires_at <= v_now) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif not v_poster_active then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif not private.has_valid_identity_verification(v_job.poster_id) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif exists (
    select 1 from public.job_applications application
    where application.job_id = p_job_id
      and application.applicant_id = auth.uid()
      and application.status not in ('withdrawn'::public.mort_application_status, 'rejected'::public.mort_application_status, 'cancelled'::public.mort_application_status)
  ) then
    v_code := 'application_already_exists'; v_message := 'You already have an application for this job.';
  elsif v_profile.date_of_birth is null then
    v_code := 'date_of_birth_required'; v_message := 'Complete age verification before applying.';
  else
    v_age := extract(year from age(v_now::date, v_profile.date_of_birth))::integer;
    if v_age < v_job.age_min or v_age > v_job.age_max then
      v_code := 'applicant_age_not_allowed'; v_message := 'Your age does not match this job’s requirements.';
    elsif not exists (
      select 1 from public.verification_cases vc
      where vc.user_id = auth.uid() and vc.verification_type = 'age'
        and vc.status = 'verified'::public.mort_verification_status
        and (vc.expires_at is null or vc.expires_at > v_now)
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

-- 6. Gate adult-side application visibility: unverified posters no longer see teen application data
CREATE OR REPLACE FUNCTION public.get_my_job_applications(p_application_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare v_user uuid:=auth.uid(); v_items jsonb; begin if v_user is null or (
    not private.is_active_user()
    and not exists (
      select 1
      from public.profiles guardian_profile
      join auth.users guardian_auth on guardian_auth.id = guardian_profile.id
      where guardian_profile.id = v_user
        and guardian_profile.role = 'guardian'::public.mort_role
        and guardian_profile.account_status = 'active'
        and guardian_profile.date_of_birth is not null
        and extract(year from age(current_date, guardian_profile.date_of_birth)) >= 18
        and guardian_auth.email_confirmed_at is not null
    )
  ) then return jsonb_build_object('ok',false,'code','active_account_required'); end if; select coalesce(jsonb_agg(jsonb_build_object('id',ja.id,'job_id',ja.job_id,'teen_id',ja.applicant_id,'status',ja.status::text,'note',ja.cover_note,'guardian_id',case
  when ja.applicant_id=v_user or exists(
    select 1
    from public.guardian_links gl
    join public.profiles guardian_profile on guardian_profile.id=gl.guardian_user_id
    join auth.users guardian_auth on guardian_auth.id=gl.guardian_user_id
    where gl.teen_user_id=ja.applicant_id
      and gl.guardian_user_id=v_user
      and gl.status='active'
      and gl.teen_consent_at is not null
      and gl.guardian_consent_at is not null
      and guardian_profile.role='guardian'::public.mort_role
      and guardian_profile.account_status='active'
      and guardian_profile.date_of_birth is not null
      and extract(year from age(current_date,guardian_profile.date_of_birth))>=18
      and guardian_auth.email_confirmed_at is not null
  ) then ja.guardian_id
  else null
end,'availability_confirmed',ja.availability_confirmed,'created_at',ja.created_at,'updated_at',ja.updated_at,'viewed_at',ja.viewed_at,'withdrawn_at',ja.withdrawn_at,'teen',jsonb_build_object('display_name',teen.display_name,'avatar_path',teen.avatar_path),'jobs',jsonb_build_object('id',j.id,'poster_id',j.poster_id,'title',j.title,'summary',j.summary,'description',j.description,'category',j.category,'location_text',case when j.remote_allowed then 'Remote' else concat_ws(', ',j.city,j.region) end,'city',j.city,'state',j.region,'status',j.status::text,'requires_guardian_approval',j.requires_guardian_approval,'adult_job_amount_cents',round(j.pay_amount*100)::integer,'mort_service_fee_cents',j.mort_service_fee_cents,'pay_amount_cents',round(j.pay_amount*100)::integer,'starts_at',j.starts_at,'ends_at',j.ends_at,'deadline_at',j.deadline_at,'expires_at',j.expires_at,'published_at',j.published_at,'updated_at',j.updated_at,'profiles',jsonb_build_object('display_name',poster.display_name,'verification_status',poster.verification_status,'avatar_path',poster.avatar_path),'schedule_type',j.schedule_type,'payment_type',j.pay_type,'payment_method',j.payment_method,'payment_timing',j.payment_timing,'verification_requirement',j.verification_requirement,'work_environment',j.work_environment,'location_type',j.location_type,'experience_level',j.experience_level,'estimated_duration_minutes',j.estimated_duration_minutes,'workers_needed',j.workers_needed,'skills_needed',to_jsonb(j.skills_needed),'physical_requirements',to_jsonb(j.physical_requirements),'equipment_provided',j.equipment_provided,'equipment_worker_brings',j.equipment_worker_brings,'special_instructions',j.special_instructions,'safety_notes',j.safety_notes,'proof_expected',j.proof_expected,'adult_supervision_present',j.adult_supervision_present,'tip_allowed',j.tip_allowed,'applications_open',j.applications_open,'is_test',false,'recurring',j.recurring,'recurrence_rule',j.recurrence_rule,'timezone',j.timezone,'urgency',j.urgency,'acceptable_transportation_methods',to_jsonb(j.acceptable_transportation_methods),'teen_min_age',j.age_min,'teen_max_age',j.age_max,'quick_accept_eligible',false)) order by ja.created_at desc,ja.id desc),'[]'::jsonb) into v_items from public.job_applications ja join public.jobs j on j.id=ja.job_id join public.profiles teen on teen.id=ja.applicant_id join public.profiles poster on poster.id=j.poster_id where (p_application_id is null or ja.id=p_application_id) and (ja.applicant_id=v_user or (j.poster_id=v_user and private.has_valid_identity_verification(v_user)) or exists (
    select 1
    from public.guardian_links gl
    join public.profiles guardian_profile on guardian_profile.id = gl.guardian_user_id
    join auth.users guardian_auth on guardian_auth.id = gl.guardian_user_id
    where gl.teen_user_id = ja.applicant_id
      and gl.guardian_user_id = v_user
      and gl.status = 'active'
      and gl.teen_consent_at is not null
      and gl.guardian_consent_at is not null
      and guardian_profile.role = 'guardian'::public.mort_role
      and guardian_profile.account_status = 'active'
      and guardian_profile.date_of_birth is not null
      and extract(year from age(current_date, guardian_profile.date_of_birth)) >= 18
      and guardian_auth.email_confirmed_at is not null
  )); return jsonb_build_object('ok',true,'items',v_items); end; $function$;

-- 7. Gate location release: recheck poster's verification validity on every access, not just at accept time
CREATE OR REPLACE FUNCTION public.get_released_job_location(p_application_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_application public.job_applications%rowtype;
  v_job public.jobs%rowtype;
  v_assignment public.job_assignments%rowtype;
  v_agreement public.job_safety_agreements%rowtype;
  v_location private.job_private_locations%rowtype;
  v_allowed boolean := false;
  v_pair_key bigint;
  v_pair_other uuid;
begin
  if v_user_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;
  select * into v_application
  from public.job_applications application
  where application.id = p_application_id
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
  end if;
  select * into v_assignment
  from public.job_assignments assignment
  where assignment.application_id = p_application_id
  for share;
  select * into v_job
  from public.jobs job
  where job.id = v_application.job_id
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
  end if;
  if v_job.status::text in ('cancelled', 'completed')
     or (v_assignment.id is not null and v_assignment.status in ('cancelled', 'completed')) then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
  end if;
  select * into v_location
  from private.job_private_locations location
  where location.job_id = v_job.id
  for share;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_configured');
  end if;
  if v_location.poster_id is distinct from v_job.poster_id then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
  end if;
  if v_job.poster_id = v_user_id then
    if not private.has_valid_identity_verification(v_user_id) then
      return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
    end if;
    v_allowed := true;
    v_pair_other := v_assignment.teen_user_id;
  else
    v_pair_other := v_job.poster_id;
    select * into v_agreement
    from public.job_safety_agreements agreement
    where agreement.application_id = p_application_id
    for share;
    v_allowed := coalesce(
      v_application.applicant_id = v_user_id
      and v_application.status = 'accepted'::public.mort_application_status
      and v_assignment.id is not null
      and v_assignment.job_id = v_job.id
      and v_assignment.teen_user_id = v_user_id
      and v_assignment.adult_user_id = v_job.poster_id
      and v_assignment.status = 'in_progress'
      and v_job.status = 'in_progress'
      and v_agreement.id is not null
      and v_agreement.status = 'confirmed'
      and v_agreement.location_version > 0
      and v_agreement.location_version = v_location.location_version
      and v_agreement.teen_confirmed_version = v_agreement.agreement_version
      and v_agreement.adult_confirmed_version = v_agreement.agreement_version,
      false
    );
  end if;
  if coalesce(v_allowed, false) is not true then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
  end if;
  if v_pair_other is not null then
    v_pair_key := pg_catalog.hashtextextended(
      least(v_user_id, v_pair_other)::text || ':' || greatest(v_user_id, v_pair_other)::text,
      0
    );
    perform pg_catalog.pg_advisory_xact_lock(v_pair_key);
  end if;
  if v_pair_other is not null and exists (
    select 1 from public.user_blocks block
    where (block.blocker_id = v_user_id and block.blocked_id = v_pair_other)
       or (block.blocker_id = v_pair_other and block.blocked_id = v_user_id)
  ) then
    return jsonb_build_object('ok', false, 'code', 'exact_location_not_released');
  end if;
  insert into private.job_private_location_access_events(actor_id, resource_type, resource_id, action, reason)
  values (v_user_id, 'job_private_location', v_job.id, 'read', 'Authorized participant accessed a restricted job location.');
  return jsonb_build_object(
    'ok', true,
    'job_id', v_job.id,
    'exact_address', v_location.exact_address,
    'arrival_instructions', v_location.arrival_instructions,
    'access_notes', v_location.access_notes,
    'latitude', v_location.latitude,
    'longitude', v_location.longitude,
    'location_version', v_location.location_version,
    'release_stage', case when v_job.poster_id = v_user_id then 'poster' else 'active_assignment' end
  );
end;
$function$;
