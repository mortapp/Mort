-- Reconstruct the live production/QA helper missing from the 2026-11-12
-- baseline dump. It must run before 20261203142405, which calls it.
-- The helper already exists in live production and QA; this migration restores
-- reproducibility in the isolated production replica and is idempotent there.

create or replace function private.is_eligible_guardian_of(p_guardian uuid, p_teen uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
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
      and au.email_confirmed_at is not null
  );
$function$;

revoke all on function private.is_eligible_guardian_of(uuid, uuid)
  from public, anon, authenticated, service_role;

-- Restore the other helper present in the live schema and called by the
-- application-acceptance path. The 2026-11-12 schema snapshot predates it.
create or replace function private.teen_blocked_pending_guardian(p_teen uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1
    from private.guardian_reconsent_required r
    where r.teen_user_id = p_teen
      and r.cleared_at is null
  )
  and not exists (
    select 1
    from public.guardian_links gl
    join public.profiles gp on gp.id = gl.guardian_user_id
    join auth.users au on au.id = gl.guardian_user_id
    where gl.teen_user_id = p_teen
      and gl.status = 'active'
      and gl.teen_consent_at is not null
      and gl.guardian_consent_at is not null
      and gp.role = 'guardian'::public.mort_role
      and gp.account_status = 'active'
      and gp.date_of_birth is not null
      and extract(year from age(current_date, gp.date_of_birth)) >= 18
      and au.email_confirmed_at is not null
  );
$function$;

revoke all on function private.teen_blocked_pending_guardian(uuid)
  from public, anon, authenticated, service_role;
