-- Keep age transitions anchored to the real current date in production while
-- allowing isolated QA to exercise the birthday boundary without changing a
-- protected date of birth.
create or replace function private.is_minor_teen_at(
  p_user_id uuid,
  p_as_of_date date
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles profile
    where profile.id = p_user_id
      and profile.role = 'teen'
      and profile.dob is not null
      and profile.dob > (p_as_of_date - interval '18 years')::date
      and profile.dob <= (p_as_of_date - interval '13 years')::date
  )
$$;

create or replace function private.apply_guardian_age_transitions_at(
  p_as_of_date date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guardian_count integer;
  v_circle_count integer;
begin
  if p_as_of_date is null then
    raise exception 'as_of_date_required';
  end if;
  perform set_config('mort.guardian_age_transition', 'true', true);
  update public.guardian_connections connection
  set status = 'revoked', unlinked_at = coalesce(unlinked_at, now()), updated_at = now()
  where connection.status in ('invited', 'active')
    and not private.is_minor_teen_at(connection.teen_id, p_as_of_date);
  get diagnostics v_guardian_count = row_count;
  update public.safety_circle_members circle
  set status = 'revoked', revoked_at = coalesce(revoked_at, now()), updated_at = now()
  where circle.status in ('invited', 'active')
    and not private.is_minor_teen_at(circle.teen_id, p_as_of_date);
  get diagnostics v_circle_count = row_count;
  update public.teen_profiles teen
  set paused_by_guardian = false, pause_reason = null
  where teen.paused_by_guardian
    and not private.is_minor_teen_at(teen.user_id, p_as_of_date);
  return jsonb_build_object(
    'guardian_links_revoked', v_guardian_count,
    'safety_circle_links_revoked', v_circle_count
  );
end;
$$;

create or replace function private.apply_guardian_age_transitions()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return private.apply_guardian_age_transitions_at(current_date);
end;
$$;

revoke all on function private.is_minor_teen_at(uuid, date),
  private.apply_guardian_age_transitions_at(date)
from public, anon, authenticated;
grant execute on function private.is_minor_teen_at(uuid, date),
  private.apply_guardian_age_transitions_at(date)
to service_role;

comment on function private.apply_guardian_age_transitions_at(date) is
'Service-only age-transition worker parameterized for isolated QA; production scheduling calls the current-date worker.';
