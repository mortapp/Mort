-- Stabilize generic-chain authorization after relocating production-only
-- December migrations. This file is written for the generic local schema
-- (profiles.dob, public.is_admin, team_hustles created without RLS).
-- Production uses supabase/production-baseline-migrations instead.
-- Do not apply this file to jxbnrkasktbhtiujkhay.

-- Staff administration must come from private.user_roles plus an active,
-- unblocked profile. profiles.role is not an authorization source.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_staff_role(array['admin']::public.mort_role[]);
$$;

revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated, service_role;

-- Marketplace participation stays fail-closed for teens outside 13-17 and
-- for staff who are not active admin grants.
create or replace function private.has_marketplace_identity(p_user_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_profile public.profiles%rowtype;
  v_policy private.trust_policy_versions%rowtype;
  v_required_level smallint;
  v_current_level smallint;
  v_is_business boolean := false;
begin
  select * into v_profile
  from public.profiles profile
  where profile.id = p_user_id;
  if v_profile.id is null or v_profile.account_status <> 'active'
     or (v_profile.blocked_until is not null and v_profile.blocked_until > now()) then
    return false;
  end if;

  if v_profile.role = 'teen' and not private.is_minor_teen(p_user_id) then
    return false;
  end if;

  if private.has_staff_role(array['admin']::public.mort_role[])
     and p_user_id = (select auth.uid()) then
    return true;
  end if;

  if v_profile.is_test_account then
    return private.has_current_sandbox_identity(p_user_id);
  end if;

  select * into v_policy from private.current_trust_policy();
  if v_policy.id is null or not v_policy.production_marketplace_enabled then
    return false;
  end if;

  if cardinality(v_policy.pilot_account_allowlist) > 0
     and not (p_user_id = any(v_policy.pilot_account_allowlist)) then
    return false;
  end if;
  if v_policy.pilot_region is not null
     and upper(coalesce(v_profile.state, '')) <> upper(v_policy.pilot_region) then
    return false;
  end if;

  select exists (
    select 1 from public.adult_profiles adult
    where adult.user_id = p_user_id
      and nullif(btrim(adult.business_name), '') is not null
  ) into v_is_business;

  v_required_level := case
    when v_profile.role = 'teen' then v_policy.minimum_teen_trust_level
    when v_is_business then v_policy.minimum_business_trust_level
    else v_policy.minimum_adult_trust_level
  end;
  v_current_level := private.compute_account_trust_level(p_user_id);

  if v_current_level < v_required_level then
    return false;
  end if;
  if v_policy.require_provider_verification
     and not private.has_current_production_identity(p_user_id) then
    return false;
  end if;
  if v_policy.require_digital_government_id and not exists (
    select 1 from public.trust_signal_events signal
    where signal.user_id = p_user_id
      and signal.signal_type = 'digital_government_id'
      and signal.environment = 'production'
      and signal.status = 'verified'
      and signal.revoked_at is null
      and (signal.expires_at is null or signal.expires_at > now())
  ) then
    return false;
  end if;
  if v_policy.require_enhanced_adult_screening
     and v_profile.role in ('adult', 'guardian')
     and not exists (
       select 1 from public.trust_signal_events signal
       where signal.user_id = p_user_id
         and signal.signal_type = 'enhanced_adult_screening'
         and signal.environment = 'production'
         and signal.status = 'verified'
         and signal.revoked_at is null
         and (signal.expires_at is null or signal.expires_at > now())
     ) then
    return false;
  end if;
  if v_policy.require_business_registry_match and v_is_business and not exists (
    select 1 from public.trust_signal_events signal
    where signal.user_id = p_user_id
      and signal.signal_type = 'business_registry_match'
      and signal.environment = 'production'
      and signal.status = 'verified'
      and signal.revoked_at is null
      and (signal.expires_at is null or signal.expires_at > now())
  ) then
    return false;
  end if;

  return true;
end;
$$;

revoke all on function private.has_marketplace_identity(uuid)
from public, anon, authenticated;

-- Team hustle rows are reachable only through SECURITY DEFINER RPCs.
alter table public.team_hustles enable row level security;
alter table public.team_hustle_members enable row level security;

revoke all privileges on table public.team_hustles from public, anon, authenticated;
revoke all privileges on table public.team_hustle_members from public, anon, authenticated;

create index if not exists team_hustles_poster_id_idx
  on public.team_hustles (poster_id);
create index if not exists team_hustle_members_user_id_idx
  on public.team_hustle_members (user_id);
create index if not exists team_hustle_members_hustle_id_idx
  on public.team_hustle_members (hustle_id);

-- Anonymous callers do not need trust-badge execution; the function already
-- requires an authenticated uid.
revoke all on function public.get_public_trust_badges(uuid) from public, anon;
grant execute on function public.get_public_trust_badges(uuid)
to authenticated, service_role;
