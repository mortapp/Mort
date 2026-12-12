-- Restore production email/password signups and password changes.
--
-- 20261121200100 (server-enforced password attestation) is live in production:
-- every non-empty password write to auth.users must carry an HMAC attestation
-- minted by the password-guard Edge Function. Neither the Vault secret nor the
-- password-guard function was deployed, so all password writes failed with
-- MORT_PASSWORD_ATTESTATION_REQUIRED (last successful signup 2026-11-26).
--
-- The Edge Function and the database must share one secret. Vault is the single
-- source of truth; this service-role-only reader lets password-guard load it at
-- cold start without a separately managed function secret. anon/authenticated
-- cannot execute it, and it is not reachable without the service-role key.
create or replace function public.service_get_password_attestation_secret()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select private.mort_password_attestation_secret()
$$;
revoke all on function public.service_get_password_attestation_secret() from public, anon, authenticated;
grant execute on function public.service_get_password_attestation_secret() to service_role;
comment on function public.service_get_password_attestation_secret() is
  'Service-role only. Shared password attestation secret for the password-guard Edge Function.';
