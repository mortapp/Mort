-- Adds the minimal guardian-facing projection. The broad guardian_reads_linked_teen_profiles policy is intentionally NOT dropped here:
-- it is dropped in a later migration once no client reads linked-teen profile rows directly.
create or replace function private.is_eligible_guardian_of(p_guardian uuid, p_teen uuid)
returns boolean
language sql stable security definer set search_path = ''
as $fn$
  select exists (
    select 1
    from public.guardian_links gl
    join public.profiles gp on gp.id = gl.guardian_user_id
    join auth.users au on au.id = gl.guardian_user_id
    where gl.guardian_user_id = p_guardian and gl.teen_user_id = p_teen
      and gl.status = 'active'
      and gl.teen_consent_at is not null and gl.guardian_consent_at is not null
      and gp.role = 'guardian'::public.mort_role and gp.account_status = 'active'
      and gp.date_of_birth is not null
      and extract(year from age(current_date, gp.date_of_birth)) >= 18
      and au.email_confirmed_at is not null);
$fn$;
revoke all on function private.is_eligible_guardian_of(uuid, uuid) from public, anon, authenticated;

create or replace function public.get_linked_teen_profile_v1(p_teen_user_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $fn$
declare v_user uuid := auth.uid(); v_row public.profiles%rowtype;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_teen_user_id is null or not private.is_eligible_guardian_of(v_user, p_teen_user_id) then
    return jsonb_build_object('ok', false, 'code', 'not_authorized');
  end if;
  select * into v_row from public.profiles where id = p_teen_user_id and role = 'teen'::public.mort_role;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'not_authorized');
  end if;
  return jsonb_build_object('ok', true, 'profile', jsonb_build_object(
    'id', v_row.id,
    'display_name', v_row.display_name,
    'username', v_row.username,
    'avatar_path', case when v_row.avatar_moderation_status = 'approved' then v_row.avatar_path else null end,
    'approximate_area', v_row.approximate_area,
    'availability', v_row.availability,
    'preferred_job_categories', v_row.preferred_job_categories,
    'account_status', v_row.account_status,
    'age_band', case when extract(year from age(current_date, v_row.date_of_birth)) < 16 then '13_15' else '16_17' end,
    'guardian_paused', v_row.guardian_paused,
    'guardian_paused_at', v_row.guardian_paused_at
  ));
end;
$fn$;
revoke all on function public.get_linked_teen_profile_v1(uuid) from public, anon;
grant execute on function public.get_linked_teen_profile_v1(uuid) to authenticated;
