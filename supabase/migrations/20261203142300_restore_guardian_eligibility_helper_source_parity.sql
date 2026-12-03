-- Restore a helper that exists in the live production and QA schemas but was
-- missing from the source migration chain. This version sorts immediately
-- before 20261203142405 so fresh local resets can apply the guardian optionality
-- migration reproducibly. Production already has the identical helper; applying
-- this migration there is idempotent and must use the approved out-of-order
-- migration procedure because later versions are already recorded.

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
