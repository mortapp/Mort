# MORT backend blockers

Date: 2026-12-23  
Production project: `jxbnrkasktbhtiujkhay`

## External approval

1. Do not apply pending production-baseline migrations until an owner reviews them. The new files are `20261223181000_backend_authorization_stabilization.sql` and `20261223191000_profile_eligibility_guards.sql`. Apply only through the established SQL-editor path.
2. Confirm every production admin has a `private.user_roles` grant before rebinding `public.is_admin()`.
3. Confirm whether production already defines `private.is_eligible_guardian_of`.
4. Configure `MORT_GOOGLE_PLAY_RTDN_AUDIENCE` and, if required, `MORT_GOOGLE_PLAY_RTDN_SERVICE_ACCOUNT` before treating Pub/Sub OIDC as enforced. The function verifies OIDC only when the audience is set.
5. Stripe live mode stays off until written Stripe and counsel approval.
6. Identity-document intake stays closed while `verification_intake_approved` is false.
7. Support chat stays closed until staffing and `SUPPORT_SCHEMA_READY` are authorized.
8. Hosted Auth settings, backups, and the live migration ledger need owner access. This environment has no production database credentials.
9. `stripe-hosted-regression` and `stripe-provider-e2e` are skipped because QA secrets are absent. Skipped is not passing.

## Merge blockers

- PR #148 conflicts with `main`.
- PR #148 and PR #149 still keep `20261204003000` in the generic chain, which contradicts this branch's relocation.
- PR #150 and this branch both edit `supabase/config.toml` and both add eligibility migrations. Merge one eligibility change, not both unmodified.
- PR #149's latest `stripe-local-regression` failed in `qa-support-evidence-lifecycle.mjs`.

## Still unverified

- Live production catalog, advisors, and deployed Edge Function flags.
- `avatar-url` Edge Function invocation on the local stack started without Edge Runtime.
- Hosted Stripe provider tests.
