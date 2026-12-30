# MORT backend release report

Date: 2026-12-23  
Branch: `cursor/backend-stabilize-e0ba`  
Pull request: #152

## Verdict

The backend on this branch does **not** meet production requirements for launch.

Engineering fixes in this pull request are implemented and locally verified. Production apply, hosted payment tests, legal gates, and operational secrets are still open. The backend is not approved for production deployment from this report.

## Readiness

| Area | Status | Notes |
|---|---|---|
| Engineering | IMPLEMENTED BUT UNVERIFIED | Local generic reset, Issue #70 baseline, replica 53/53 journeys, 108/108 authz, and 45/45 password checks passed. New-head CI has not finished. Live production catalog was not read. |
| Legal | BLOCKED BY EXTERNAL APPROVAL | Teen rewarded ads are denied in the generic migration, pending legal review. Guardian and age rules stay 13-17. Counsel approval is not recorded here. |
| Payment | BLOCKED BY EXTERNAL APPROVAL | Stripe live mode stays off. Hosted Stripe jobs were skipped. Google Play RTDN OIDC is implemented but not enforced until the audience secret is configured. |
| Operational | BLOCKED BY EXTERNAL APPROVAL | Pending migrations, Auth dashboard, backups, and function secrets need owner action. |
| Overall launch | INCOMPLETE | Backend launch requirements are not met. |

## Implementation report

See `BACKEND_IMPLEMENTATION_REPORT.md`.

## Changed files and commits

Base commit before this pass: `dc6d57b0`.

This pass changes:

- `supabase/production-baseline-tests/team_hustle_location_notes_privacy.test.sql`
- `supabase/migrations/20261223190000_profile_eligibility_and_teen_ad_guards.sql`
- `supabase/production-baseline-migrations/20261223191000_profile_eligibility_guards.sql`
- `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt`
- `supabase/production-baseline-migrations/README.md`
- `supabase/production-baseline-tests/profile_eligibility_guards.test.sql`
- `supabase/functions/google-play-rtdn/index.ts`
- `supabase/functions/_shared/google_oidc.ts`
- `supabase/functions/_tests/google_oidc_test.ts`
- `scripts/play-release-qa-helpers.mjs`
- `scripts/qa/play-release-qa-target.test.mjs`
- `scripts/qa-avatar-storage.mjs`
- `scripts/qa-complete-multi-user-isolation.mjs`
- `BACKEND_AUDIT.md`
- `BACKEND_IMPLEMENTATION_REPORT.md`
- `BACKEND_TEST_RESULTS.md`
- `BACKEND_BLOCKERS.md`
- `BACKEND_RELEASE_REPORT.md`
- `scripts/local-supabase-start.ps1`
- `.gitignore`
- `scripts/qa/backend-authorization-stabilization.test.mjs`

Earlier commit on this branch: `dc6d57b0` `fix(backend): stabilize authz, repair generic migrations, and harden Edge Functions`.

## Acceptance report

Local acceptance for this pass:

- Generic migration chain replayed cleanly, including the relocated December files remaining outside `supabase/migrations`.
- Production replica rebuilt from the recovery dump, pending migrations applied locally, journeys 53/53, authz 108/108, password 45/45.
- Issue #70 privacy regression passed after the fixture repair.
- Local under-13 gate passed with `MORT_QA_TARGET=local`.

Not accepted as passing:

- Hosted Stripe regression and provider e2e, both skipped.
- Live production verification.
- New-head GitHub CI, until it finishes.

## Production deployment checklist

Do not run these steps from this agent.

1. Review pending files in `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt`.
2. Confirm admin users have `private.user_roles` grants.
3. Apply approved SQL through the SQL editor, never `supabase db push`.
4. Deploy changed Edge Functions only after the SQL they depend on is live.
5. Set `MORT_GOOGLE_PLAY_RTDN_AUDIENCE` before requiring OIDC.
6. Keep Stripe live mode, verification intake, and support chat closed until their separate approvals.
7. Re-read production grants for `profiles` date of birth and `guardian_setup_status`.
8. Run hosted QA only against an approved non-production project. Never use `rakjydmgwwgtdislanbt`.

## Rollback plan

These migrations are additive. If an approved production apply must be reversed:

1. Drop trigger `profiles_protect_eligibility_fields` and function `public.protect_profile_eligibility_fields()`.
2. Restore the previous `guardian_setup_status` column grant only if the owner explicitly wants the old client write path. Do not restore date-of-birth client writes.
3. Restore the previous `public.is_admin()` definition only after confirming staff lockout.
4. Redeploy the previous `google-play-rtdn` function if OIDC verification rejects the live push subscription.
5. Do not delete user rows, disable RLS, or drop team-hustle tables as part of rollback.

## Status key

- VERIFIED COMPLETE: proven by a fresh local or CI run in this pass.
- IMPLEMENTED BUT UNVERIFIED: code is on the branch, and a required environment or CI result is still missing.
- INCOMPLETE: required work is not done.
- BLOCKED BY EXTERNAL APPROVAL: engineering cannot finish it alone.
- NOT APPLICABLE: outside this backend change.
