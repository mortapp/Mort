-- Keep the marketplace feed payload below PostgreSQL function-call argument limits.
-- Authorization, release gates, filtering, pagination, and payload fields remain unchanged.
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
  if not found or v_profile.role::text <> 'teen' or v_profile.account_status <> 'active' then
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
        return jsonb_build_object('ok', false, 'code', 'invalid_job_feed_cursor');
      end;
    else
      begin
        v_cursor_pay := p_cursor_value::numeric;
      exception when others then
        return jsonb_build_object('ok', false, 'code', 'invalid_job_feed_cursor');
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
          and vc.status::text = 'verified'
          and (vc.expires_at is null or vc.expires_at > now())
      ) then 'approved' else 'pending' end as poster_verification_status,
      coalesce(j.published_at, j.created_at) as feed_published_at,
      coalesce(j.starts_at, 'infinity'::timestamptz) as feed_start_at
    from public.jobs j
    join public.profiles p on p.id = j.poster_id
    where p.account_status = 'active'
      and j.status::text = 'open'
      and j.safety_review_status = 'approved'
      and j.applications_open
      and (
        v_profile.is_test_account
        or (not coalesce(j.is_test, false) and not coalesce(j.created_by_qa, false))
      )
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
            and vc.status::text = 'verified'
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
      )
    ) || jsonb_build_object(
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
      'travel_radius_miles', null,
      'acceptable_transportation_methods', to_jsonb(v_job.acceptable_transportation_methods),
      'transportation_considerations', null,
      'teen_min_age', v_job.age_min,
      'teen_max_age', v_job.age_max,
      'distance_status', 'unavailable',
      'transportation_match', case
        when cardinality(v_profile.transportation_methods) = 0 then null
        else v_job.acceptable_transportation_methods
          && v_profile.transportation_methods
      end,
      'match_explanation', case
        when cardinality(v_profile.transportation_methods) = 0 then
          'Distance is not calculated. Review the general area and travel options before applying.'
        when v_job.acceptable_transportation_methods
          && v_profile.transportation_methods then
          'A saved travel method matches. Distance is not calculated; compare the general area with your travel limits.'
        else
          'No saved travel method matches. Distance is not calculated.'
      end,
      'quick_accept_eligible', v_job.quick_accept_eligible
    ));
  end loop;

  return jsonb_build_object(
    'ok', true,
    'items', v_items,
    'distance_calculated', false,
    'has_more', v_has_more,
    'next_cursor', case when v_has_more then v_cursor else null end
  );
end;
$function$;
