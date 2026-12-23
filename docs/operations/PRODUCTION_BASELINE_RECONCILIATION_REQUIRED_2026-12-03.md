# Production baseline reconciliation required — 2026-12-03

**Status: BLOCKED. Do not certify the production replica, merge the consolidated mobile PR, or authorize a production deployment from the current baseline.**

## Evidence

- Authoritative production project: `jxbnrkasktbhtiujkhay`.
- Current production migration ledger: **138 applied migrations**, latest `20261203202241_unify_team_hustle_marketplace_killswitch`.
- The pinned production baseline dump is dated 2026-11-12, with a separate replay of the 2026-11-13 through 2026-11-15 ledger.
- The live migration ledger contains 21 additional applied entries dated 2026-11-24 through 2026-11-29 that are not yet represented in the pinned baseline replay manifest. Timestamp/name matching is not sufficient to conclude that SQL source is absent: related SQL may exist under a different historical filename or timestamp. Their exact source-to-ledger mapping remains unverified.
- The production release-control row currently reports `release_mode='production_public'`, `maintenance_mode=false`, `public_marketplace_enabled=true`, and `real_document_collection=true`. These values were read only; no production row was changed.
- Supabase Auth leaked-password protection is currently disabled.
- `public.get_account_deletion_receipt_status(text)` is currently executable by `anon` and `authenticated` and is `SECURITY DEFINER`. Its current implementation returns only receipt status after validating a 64-character token and expiry; a pending migration moves the implementation into a non-PostgREST schema behind an invoker-only public wrapper.
- `private.has_staff_role(public.mort_role[])` is live with the active-account and `blocked_until` predicate, but its catalog ACL currently grants EXECUTE only to `postgres`. Authenticated callers have private-schema USAGE but not helper EXECUTE. **21 RLS policies reference this helper.** `anon` also has no EXECUTE. A forward-only ACL repair granting EXECUTE to `authenticated` and retaining the anon denial is staged as `20261204010000_restore_authenticated_staff_role_helper_execute.sql`; it has not been applied.
- The owner-applied `20261204003000_close_verification_intake_until_second_approval` migration added `verification_intake_approved=false`, the `verification_cases_intake_gate` trigger, and restrictive Storage INSERT policy. Live verification confirmed the bit is false, the trigger is present, and the policy checks the second approval bit and caller folder. `get_release_mode_status()` and `get_runtime_feature_status()` still return the legacy `real_document_collection=true`; the database write boundary is nevertheless closed. Pending `20261204020000_harden_verification_evidence_account_eligibility.sql` adds active teen/adult, age and confirmed-email checks. Pending `20261204030000_publish_effective_verification_intake_status.sql` exposes the effective approval state through a narrow `SECURITY INVOKER` RPC. Mobile now requires this explicit second approval to show document collection as enabled and defaults to unavailable when the RPC is missing; this is source-only until the RPC migration is approved and applied.
- The security advisor reports 81 authenticated-executable `SECURITY DEFINER` functions. This is an audit inventory, not proof that all 81 are vulnerable; each exposed RPC must retain explicit caller/staff authorization and a fixed search path. The private legal-holds table has RLS enabled with no policies, which is intentional deny-by-default behavior.

## Unreconciled applied migration ledger entries

The production ledger lists these 21 post-baseline entries. Each must be matched to its exact SQL source or accounted for by a verified schema-baseline export before the replica can be certified:

- `20261124132645` — `enable_pg_net_for_deletion_scheduler_prerequisite`
- `20261124132905` — `enable_pg_cron_for_deletion_scheduler_prerequisite`
- `20261126233017` — `adult_identity_verification_gate_v1`
- `20261126234508` — `disable_graphql_endpoint_for_client_roles`
- `20261126234738` — `account_deletion_request_api_and_processor_state`
- `20261126235004` — `account_deletion_immediate_suspend_and_restore_on_cancel`
- `20261126235532` — `account_deletion_hardening_staff_queue_and_alerts`
- `20261126235807` — `account_deletion_worker_vault_secret`
- `20261127001654` — `staff_role_requires_active_account`
- `20261127010040` — `require_poster_identity_for_application_actions_and_resume`
- `20261127010355` — `auto_pause_open_jobs_of_unverified_posters`
- `20261127153912` — `missed_checkin_escalation_schema_and_worker`
- `20261127211144` — `add_adult_identity_verification_gate`
- `20261127212102` — `add_team_hustle_identity_verification_gate`
- `20261127213245` — `add_guardian_safe_teen_profile_rpc`
- `20261127221246` — `missed_checkin_late_completion_staff_queue_and_resolution_fix`
- `20261127221309` — `guardian_age_transitions_and_guardian_eligibility_worker`
- `20261127221316` — `guardian_linked_teen_profile_projection_v1_function_only`
- `20261127221323` — `schedule_missed_checkin_and_guardian_age_workers`
- `20261128174606` — `20261128_verification_applicant_message`
- `20261129212325` — `remove_broad_guardian_profile_select_and_redundant_rpc`

The three 2026-12-03 migrations are separately recorded in `APPLIED_PRODUCTION_MIGRATIONS.txt`:
`20261203142405`, `20261203143819`, and `20261203202241`. The helper reconstruction in that list restores only one function; it does **not** account for these 21 later ledger entries.

## Current CI observations

- Production-replica acceptance initially reported 163 functions versus 164 in the recorded fingerprint. The deterministic manifest contains 163 entries and its aggregate function hash matches the pinned baseline hash exactly; the other fingerprint categories also match. The recorded count was stale by one and is corrected to 163. This reconciles only the pinned 2026-11-16 catalog replay; it does not reconcile the 21 later production ledger entries that are not yet represented in the pinned replay manifest.
- The clean replay first exposed a role-enum ordering problem. A new `20260730105959_mort_role_compat_enum_bootstrap.sql` now creates the production compatibility enum before the later identity migrations; the later enum migration is idempotent, onboarding role assignment is derived from `profiles.role`, and staff/team-hustle comparisons explicitly normalize through text. No profile role column was renamed or retyped.
- The first marketplace visibility policy then exposed three additional production enum dependencies: `mort_job_status`, `mort_verification_status`, and `mort_application_status`. The same early bootstrap now creates all three using the exact production label sequences; the marketplace policy compares job/verification status and generic profile-role columns through text so the generic `job_status`/`user_role` enums and production `mort_*` enums remain compatible without retyping data.
- The marketplace visibility policy also referenced `public.verification_cases`, which is present in production but absent from the generic initial schema. A compatibility migration at `20261031234100_restore_verification_cases_metadata_compatibility.sql` restores the exact metadata column set, profile FKs, type/message constraints, indexes, FORCE RLS, owner/staff policies, and least-privilege grants. It seeds no rows, creates no evidence objects, and does not open document intake.
- The marketplace eligibility function also reads `public.user_blocks`. Production has a physical table, while the generic initial schema has the participant-scoped `public.blocks` table. A compatibility migration at `20261031234200_user_blocks_read_compatibility_view.sql` provides a read-only `security_invoker` view over `blocks` only when the name is absent; it leaves a production physical table unchanged and exposes no client write privileges.
- The next replay exposed a base-schema DOB naming difference: the original app schema stores `profiles.dob`, while the later production contract expects `profiles.date_of_birth`. A compatibility migration at `20261031232000` adds and synchronizes the canonical column without dropping `dob`. Its trigger is ordered before age enforcement, and the age guard now covers updates to either name and compares roles across enum representations. The exact-head replay must still confirm this chain end to end.
- The next clean-reset replay then exposed a production-only `public.job_assignments` table dependency in the participant RLS migration. The protected production schema dump and live catalog were used to restore the exact column/constraint/index contract in `20261031234600_restore_job_assignments_compatibility.sql`. The generic app schema exposes `job_applications` as a view over `applications`, so the compatibility FK resolves to the physical backing table; production uses its physical `job_applications` table. Participant SELECT policy is installed before the later helper exists, then the staff read path is added after `private.has_staff_role()` is created. The exact-head replay must still confirm this dependency chain.
- A subsequent full-replay attempt applied the role/DOB bridge, fail-closed `mort_release_control` compatibility table, assignment table and proof-upload assignment column, then reached `20261101001500_hide_jobs_from_inactive_posters.sql`. It failed while creating the staff portion of `jobs_select_visible` because `private.has_staff_role(public.mort_role[])` was not created until the November 14 helper migration. The exact production `private.user_roles` table and `private.has_staff_role()` implementation have now been bootstrapped in `20261031235900_bootstrap_active_staff_role_helper.sql`; the later helper migration is idempotent. This exact-head replay still needs a completed result.
- The Stripe startup diagnostic now retains the final 20,000 characters so the actionable CLI failure is preserved. Stripe provider E2E and hosted provider checks remain intentionally skipped without provider credentials/approval.
- Flutter contract tests were updated to reflect the active caller-bound v2/RPC paths instead of obsolete placeholder throws. The latest CI run flagged formatter drift in two modified tests; the exact Dart 3.47.2 formatting was captured and applied. The next exact-head run must complete format, analyze, and all tests before they count as passes.
- Website validation passed on its latest completed code head. The Vercel preview had previously been rate-limited by the provider; that is not evidence of a successful preview deployment.
- The owner-applied verification-intake close `20261204003000_close_verification_intake_until_second_approval.sql` is in the applied ledger; its live bit/trigger/Storage gate were verified read-only. Follow-up eligibility hardening `20261204020000`, staff ACL repair `20261204010000`, effective-status RPC `20261204030000`, safety-report review RPC `20261203230000`, and receipt-wrapper `20261203240000` remain pending source-only. The minimal duplicate support-ticket migration was removed. The canonical support schema and RPC source chain must be reconciled separately; the narrow `support_internal_authorize()` probe does not provision that schema.

## Remediation sources queued for approval

The following sources are in `PENDING_PRODUCTION_APPROVAL.txt`; none has been applied to production:

- **Verification intake** — `20261204003000` is applied. The false-by-default `verification_intake_approved` bit, evidence-bearing case INSERT trigger, and restrictive Storage INSERT policy close database write paths while legacy runtime status functions still report `real_document_collection=true`. `20261204020000` stages additional role/status/age/email eligibility checks; `20261204030000` stages an invoker-only effective readiness RPC. Mobile source now requires explicit second approval and fails closed when the RPC is absent. Both migrations remain unapplied.
- **Safety reports** — adds a staff-only audited RPC. The public wrapper is `SECURITY INVOKER`; the private mutation checks active admin/moderator authorization and writes the audit event in the same transaction.
- **Support authorization probe** — grants only the narrow service-role-only `support_internal_authorize()` admission check. It does not provision support tables, ticket RPCs, the chatbot schema, or evidence storage; it is not sufficient to enable support.
- **Staff RLS helper ACL repair** — grants `authenticated` EXECUTE on the caller-bound `private.has_staff_role()` helper while keeping anon denied. This is required because 21 live RLS policies call the helper; the currently applied ACL is owner-only.
- **Account-deletion receipt lookup** — moves the `SECURITY DEFINER` implementation into the non-PostgREST `receipt_api` schema and keeps a narrow public `SECURITY INVOKER` wrapper.

The website report-review flag `MORT_ADMIN_REPORT_REVIEW_ENABLED` defaults to false and must stay disabled until its RPC migration is applied and verified. The integration website support inbox uses an email fallback and performs no ticket-table queries; production `main` still contains stale ticket-table reads. The integration Edge Function source has a server-only `SUPPORT_SCHEMA_READY` gate, but the deployed production support Edge Functions do not contain it yet. Keep the integration gate unset/false and do not enable endpoints until the canonical support schema/RPCs are restored and the guarded source is deployed through the reviewed process.

## Safe resolution

1. Do not guess or fabricate historical SQL, and do not treat a timestamp mismatch alone as proof that a source file is absent.
2. Use a protected GitHub environment to generate a fresh schema-only export from the authoritative production project, including MORT customizations in `public`, `private`, and relevant Supabase-managed schemas.
3. Preserve ACLs, RLS policies, triggers, functions, extensions, and scheduled-job definitions; do not export user rows or evidence contents.
4. Encrypt the schema artifact before storing it as a GitHub artifact or repository snapshot.
5. Restore it into an isolated local Postgres/Supabase replica and run the full journey, RLS, password, guardian, verification, support, report, and deletion suites.
6. Keep the current production baseline and the new export versioned so future diffs are auditable.
7. Enable Supabase leaked-password protection only after validating the existing custom password guard and account recovery flows.
8. Independently approve the verification process before enabling real document collection. The new database approval bit defaults to false; it is not a substitute for that review.

Supabase's default `db dump` excludes managed schemas such as `auth` and `storage`; it is not sufficient by itself for a full MORT baseline. Use a pg-delta/declarative export or an explicitly scoped schema-only dump that preserves MORT's customizations to those schemas.

## Required protected inputs

- `SUPABASE_DB_PASSWORD`
- `SUPABASE_ACCESS_TOKEN` (for the Supabase CLI/management workflow)
- `MORT_BACKUP_ENCRYPTION_KEY`
- Protected environment reviewer approval

No production data export or production mutation is authorized by this document. No Stripe activation or payouts were performed during this remediation.


## Verified correction — 2026-12-07

This document's earlier ledger-gap section is a historical snapshot and is superseded by the current reconciliation evidence:

- The authoritative production project currently has **146 applied migrations**, latest `20261206154300`.
- `supabase/production-baseline-migrations/LEDGER_SOURCE_RECONCILIATION_2026-12-07.json` records **48 verified source-to-ledger matches**: 27 Nov 13–15 recovery migrations matched after removing their documented provenance header and normalizing at most one boundary LF, plus 21 Nov 24–29 migrations matched to their exact SQL payloads (allowing one terminal LF).
- The pinned 73-migration Nov 12 baseline archive passed its SHA-256 manifest verification; its one documented recovery matched the authoritative ledger hash.
- The live `private.has_staff_role(public.mort_role[])` helper now grants EXECUTE to authenticated callers and remains unavailable to anon. A live privilege check confirms authenticated execution.
- The common-job safety-report forward migration (`20261206235704`) and anonymous-RPC revocation migration (`20261206235800`) are present in the integration source but are **not applied to production**. Live inspection confirms the old safety-report implementation remains active and six authenticated-only RPCs remain anon-executable until the reviewed migrations are applied. The capability-token receipt endpoint is separately addressed by the pending invoker-wrapper migration.
- This resolves the previously listed 21 Nov 24–29 source-mapping gap. It does **not** certify a full clean migration replay or production-replica acceptance; those remain blocked pending an isolated replay and exact-head CI evidence.

No production mutation was performed as part of this correction.
