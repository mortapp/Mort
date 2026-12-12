# Pending migrations resolved on 2026-12-12

Each was dry-run inside a rolled-back transaction on `jxbnrkasktbhtiujkhay` with assertions (negative control first: tests fail on the unpatched schema), then applied and re-tested. Tests: `../production-baseline-tests/dryrun/`.

| Source | Result |
|---|---|
| `20261122150000_staff_role_active_account.sql` | superseded by applied 20261127001654 + 20261203150000 (live has_staff_role checks active + blocked_until) |
| `20261122154000_support_internal_auth_probe.sql` | superseded by applied 20261205045000_support_authorize_fail_closed |
| `20261203230000_admin_safety_report_review_rpc.sql` | applied 20261212143555 (+staff conflict-of-interest guard) |
| `20261203240000_account_deletion_receipt_invoker_wrapper.sql` | applied 20261212143219 |
| `20261204010000_restore_authenticated_staff_role_helper_execute.sql` | superseded: live ACL already grants authenticated, denies anon (verified 2026-12-12) |
| `20261204020000_harden_verification_evidence_account_eligibility.sql` | applied 20261212143407 |
| `20261204030000_publish_effective_verification_intake_status.sql` | applied 20261212143407 |
| `20261206110000_harden_message_safety_unicode_isolates.sql` | applied 20261212143629 |
| `20261206120000_add_safety_report_reported_category.sql` | applied 20261212143555 |
| `20261206235704_safety_report_common_job_context_binding.sql` | applied 20261212143555 |
| `20261206235800_revoke_anon_execute_authenticated_rpcs.sql` | applied 20261212143210 |
| `20261207180500_mort_current_staff_roles_rpc.sql` | applied 20261212143629 |
| `20261121170000_job_execution_gate_accepts_verified_status.sql` | applied 20261212151454 (prod gate accepted only `approved`; only the predicate differed, verified by body diff) |

## Manifest reconciliation against the production ledger (2026-12-12)

`APPLIED_PRODUCTION_MIGRATIONS.txt` was compared with `supabase_migrations.schema_migrations` on `jxbnrkasktbhtiujkhay` (157 rows). Every production version after the pinned 2026-11-12 baseline and the 27 recovered 2026-11-13..15 sources is now listed, with one fix:

- `20261205045000_support_authorize_fail_closed` was in the production ledger with **null `statements`** (applied without a recorded payload) and absent from the manifest. Live `public.support_internal_authorize()` was compared to `supabase/migrations/20261205045000_support_authorize_fail_closed.sql`: byte-identical logic to the `main` source (`function`/`namespace` aliases); EXECUTE is service_role only. The source was copied here and inserted in ledger order.

New production entries this session: 20261212150316 support port, 20261212150755 guardian invite response, 20261212151014 attestation secret reader, 20261212151454 job execution gate.

## Remaining PENDING entries — not to be applied

Each remaining entry was dry-run (rolled back) and its function bodies compared with production. None is a production gap; all are covered by equivalent or newer production migrations. They stay in `PENDING_PRODUCTION_APPROVAL.txt` only because the replica runner overlays them; retire that overlay in a reviewed CI change.

| Source | Production status |
|---|---|
| `20261116120000_onboarding_activation_and_staff_review_boundaries.sql` | all 8 function bodies identical to production |
| `20261101004000_guardian_invite_codes_table.sql` | table already exists in production |
| `20261101004200_guardian_connection_consent_and_invite_limits.sql` | production uses the physical-table layout; superseded |
| `20261101004500_require_active_guardian_for_teen_access.sql` | applied as 20261101001528; response shape fixed by 20261212150755 |
| `20261101010000_limit_message_sends_to_safe_rpc.sql` | applied as 20261101001842; direct `messages` insert revoked (verified) |
| `20261121200000_password_guard_signup_quota_stage.sql` | functions identical in production |
| `20261121200100_server_enforced_password_attestation.sql` | functions identical; triggers active on `auth.users` (password-guard now deployed, see below) |
| `20261119100000_account_deletion_processor_port.sql`, `20261122151000_deletion_lease_identity_and_receipt.sql`, `20261122152000_deletion_unapproved_application_cascades.sql` | production has the newer 20261126234738..235807 deletion series plus 20261212143219; applying these would roll back newer bodies. Do not apply. |

## Password signup outage (found and fixed 2026-12-12)

The attestation triggers were active in production while `password-guard` was not deployed and the web flag was off, so every password signup and change was rejected (`MORT_PASSWORD_ATTESTATION_REQUIRED`; last successful signup 2026-11-26). Fix: Vault secret `mort_password_attestation_secret` created server-side, `public.service_get_password_attestation_secret()` (service_role only) applied, `password-guard` deployed with a Vault fallback, `MORT_PASSWORD_GUARD_ENABLED=true` set on Vercel production for mort-web and the production build redeployed. Verified: guarded mobile signup and mortapp.org signup create users and request confirmation email; direct `/auth/v1/signup` with a forged attestation is rejected; weak / HIBP-leaked passwords are rejected. Synthetic accounts were deleted.
