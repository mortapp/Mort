-- Reconcile the guardian eligibility helper with the production definition.
-- The helper had been deployed out-of-band; this migration records its
-- canonical source after the guardian-link schema has reached its current form.

create or replace function private.is_eligible_guardian_of(
  p_guardian uuid,
  p_teen uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.guardian_links gl
    join public.profiles gp on gp.id = coalesce(nullif(to_jsonb(gl)->>'guardian_user_id', ''), nullif(to_jsonb(gl)->>'guardian_id', ''))::uuid
    join auth.users au on au.id = coalesce(nullif(to_jsonb(gl)->>'guardian_user_id', ''), nullif(to_jsonb(gl)->>'guardian_id', ''))::uuid
    where coalesce(nullif(to_jsonb(gl)->>'guardian_user_id', ''), nullif(to_jsonb(gl)->>'guardian_id', ''))::uuid = p_guardian
      and coalesce(nullif(to_jsonb(gl)->>'teen_user_id', ''), nullif(to_jsonb(gl)->>'teen_id', ''))::uuid = p_teen
      and to_jsonb(gl)->>'status' = 'active'
      and nullif(to_jsonb(gl)->>'teen_consent_at', '') is not null
      and nullif(to_jsonb(gl)->>'guardian_consent_at', '') is not null
      and gp.role = 'guardian'::public.mort_role
      and gp.account_status = 'active'
      and gp.date_of_birth is not null
      and extract(year from age(current_date, gp.date_of_birth)) >= 18
      and au.email_confirmed_at is not null
  );
$function$;

revoke all on function private.is_eligible_guardian_of(uuid, uuid)
  from public, anon, authenticated;
