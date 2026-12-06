CREATE OR REPLACE FUNCTION public.get_guardian_linked_teen_profile(p_teen_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_profile public.profiles%rowtype;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_fully_consented_guardian(p_teen_id) then
    return jsonb_build_object('ok', false, 'code', 'not_authorized');
  end if;
  select * into v_profile from public.profiles where id = p_teen_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'not_found');
  end if;
  return jsonb_build_object(
    'ok', true,
    'profile', jsonb_build_object(
      'id', v_profile.id,
      'display_name', v_profile.display_name,
      'avatar_path', v_profile.avatar_path,
      'bio', v_profile.bio,
      'city', v_profile.city,
      'region', v_profile.region,
      'account_status', v_profile.account_status,
      'verification_status', v_profile.verification_status,
      'availability', v_profile.availability,
      'preferred_job_categories', v_profile.preferred_job_categories,
      'transportation_methods', v_profile.transportation_methods,
      'max_travel_distance_miles', v_profile.max_travel_distance_miles,
      'max_travel_minutes', v_profile.max_travel_minutes,
      'walking_distance_only', v_profile.walking_distance_only,
      'guardian_transportation_possible', v_profile.guardian_transportation_possible,
      'guardian_setup_status', v_profile.guardian_setup_status,
      'guardian_paused', v_profile.guardian_paused,
      'guardian_paused_at', v_profile.guardian_paused_at,
      'guardian_paused_by', v_profile.guardian_paused_by,
      'onboarding_completed_at', v_profile.onboarding_completed_at
    )
  );
end;
$function$;
