-- Production-shaped authorization stabilization for jxbnrkasktbhtiujkhay.
-- Pending explicit production approval. Do not apply from this branch.
-- Creates missing guardian helper functions only when they are absent, then
-- binds public.is_admin() to private.has_staff_role when that function exists.

do $helpers$
begin
  if to_regclass('public.guardian_links') is null then
    raise notice 'guardian_links is absent; skipping guardian helper repair';
    return;
  end if;

  if to_regprocedure('private.is_eligible_guardian_of(uuid,uuid)') is null then
    execute $fn$
      create function private.is_eligible_guardian_of(p_guardian_id uuid, p_teen_id uuid)
      returns boolean
      language sql
      stable
      security definer
      set search_path = ''
      as $body$
        select p_guardian_id is not null
          and p_teen_id is not null
          and exists (
            select 1
            from public.guardian_links gl
            join public.profiles guardian_profile
              on guardian_profile.id = gl.guardian_user_id
            join public.profiles teen_profile
              on teen_profile.id = gl.teen_user_id
            where gl.guardian_user_id = p_guardian_id
              and gl.teen_user_id = p_teen_id
              and gl.status = 'active'
              and gl.teen_consent_at is not null
              and gl.guardian_consent_at is not null
              and guardian_profile.role = 'guardian'::public.mort_role
              and guardian_profile.account_status = 'active'
              and guardian_profile.date_of_birth is not null
              and extract(year from age(current_date, guardian_profile.date_of_birth)) >= 18
              and teen_profile.role = 'teen'::public.mort_role
              and teen_profile.date_of_birth is not null
              and extract(year from age(current_date, teen_profile.date_of_birth)) between 13 and 17
          );
      $body$;
    $fn$;
    execute 'revoke all on function private.is_eligible_guardian_of(uuid, uuid) from public, anon, authenticated';
  end if;

  if to_regprocedure('private.teen_blocked_pending_guardian(uuid)') is null then
    execute $fn$
      create function private.teen_blocked_pending_guardian(p_teen_id uuid)
      returns boolean
      language sql
      stable
      security definer
      set search_path = ''
      as $body$
        select p_teen_id is not null
          and not exists (
            select 1
            from public.guardian_links gl
            where gl.teen_user_id = p_teen_id
              and private.is_eligible_guardian_of(gl.guardian_user_id, gl.teen_user_id)
          );
      $body$;
    $fn$;
    execute 'revoke all on function private.teen_blocked_pending_guardian(uuid) from public, anon, authenticated';
  end if;
end
$helpers$;

do $admin$
begin
  if to_regprocedure('public.is_admin()') is not null
     and to_regprocedure('private.has_staff_role(public.mort_role[])') is not null then
    execute $fn$
      create or replace function public.is_admin()
      returns boolean
      language sql
      stable
      security definer
      set search_path = ''
      as $body$
        select private.has_staff_role(array['admin']::public.mort_role[]);
      $body$;
    $fn$;
    execute 'revoke all on function public.is_admin() from public, anon';
    execute 'grant execute on function public.is_admin() to authenticated, service_role';
  end if;
end
$admin$;

do $probes$
begin
  -- RLS policies run as the caller. guardian_reads_linked_teen_profiles calls
  -- private.is_fully_consented_guardian, so authenticated must keep EXECUTE.
  -- Anonymous callers still cannot probe the relationship.
  if to_regprocedure('private.is_guardian_paused(uuid)') is not null then
    execute 'revoke all on function private.is_guardian_paused(uuid) from public, anon';
    execute 'grant execute on function private.is_guardian_paused(uuid) to authenticated, service_role';
  end if;
  if to_regprocedure('private.is_fully_consented_guardian(uuid)') is not null then
    execute 'revoke all on function private.is_fully_consented_guardian(uuid) from public, anon';
    execute 'grant execute on function private.is_fully_consented_guardian(uuid) to authenticated, service_role';
  end if;
end
$probes$;

do $team$
begin
  if to_regclass('public.team_hustles') is not null then
    execute 'alter table public.team_hustles enable row level security';
    execute 'revoke all privileges on table public.team_hustles from anon';
    execute 'revoke insert, update, delete, truncate, references, trigger on table public.team_hustles from authenticated';
  end if;
  if to_regclass('public.team_hustle_members') is not null then
    execute 'alter table public.team_hustle_members enable row level security';
    execute 'revoke all privileges on table public.team_hustle_members from anon, authenticated';
  end if;
end
$team$;
