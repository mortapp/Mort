# Production baseline reconciliation required — 2026-12-03

**Status: BLOCKED. Do not certify the production replica, merge the consolidated mobile PR, or authorize a production deployment from the current baseline.**

## Evidence

- Authoritative production project: `jxbnrkasktbhtiujkhay`.
- Current production migration ledger: **138 applied migrations**, latest `20261203202241_unify_team_hustle_marketplace_killswitch`.
- The pinned production baseline dump is dated 2026-11-12, with a separate replay of the 2026-11-13 through 2026-11-15 ledger.
- The live migration ledger contains 21 additional applied migrations dated 2026-11-24 through 2026-11-29 that are not represented as SQL files in the current GitHub repository or baseline replay list.
- The production release-control row currently reports `release_mode='production_public'`, `maintenance_mode=false`, `public_marketplace_enabled=true`, and `real_document_collection=true`. These values were read only; no production row was changed.
- Supabase Auth leaked-password protection is currently disabled.
- `public.get_account_deletion_receipt_status(text)` is currently executable by `anon` and `authenticated` and is `SECURITY DEFINER`. Its current implementation returns only receipt status after validating a 64-character token and expiry; a pending migration moves the implementation into a non-PostgREST schema behind an invoker-only public wrapper.
- `public.submit_my_verification_evidence_v1(text,text)` does not independently check an operational approval gate, and the current verification-evidence Storage insert policy checks the caller's folder without checking a second approval bit.
- The security advisor reports 81 authenticated-executable `SECURITY DEFINER` functions. This is an audit inventory, not proof that all 81 are vulnerable; each exposed RPC must retain explicit caller/staff authorization and a fixed search path. The private legal-holds table has RLS enabled with no policies, which is intentional deny-by-default behavior.

## Missing applied migration versions

The production ledger lists these post-baseline migrations that must be represented in a refreshed replica:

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
`20261203142405`, `20261203143819`, and `20261203202241`. The helper reconstruction in that list only restores one function; it does **not** replace the missing 21 migrations.

## Current CI observations

- Production-replica acceptance produced a local fingerprint with 163 functions versus 164 in the recorded baseline. The aggregate function hash is identical; other reported object counts/hashes match. Do not change the baseline count until the function manifest explains the discrepancy.
- The clean backup/restore replay currently reports `type "public.mort_role" does not exist` while applying `20261031224305_fix_onboarding_account_user_id_ambiguity.sql`. The checked-in migration source now uses `public.user_role`; a checkout/source diagnostic is required to establish why the runner's SQL error still names `public.mort_role`.
- The Stripe local-regression job's Supabase startup failure was truncated before the actionable tail. `safeCliDiagnostics` has been changed to retain the trailing 20,000 characters; the next run must capture the actual failure before a code fix is claimed.
- The Flutter authoritative job identified formatter drift in `flutter_mort/test/transportation_preferences_test.dart`. The exact Dart formatter output was captured from CI and must be applied before the Flutter test/analyze results can count as passes.
- The 2026-12-03 source migrations for verification intake, report review, support tickets, and receipt lookup are not applied to production.

## Remediation sources queued for approval

The following sources are in `PENDING_PRODUCTION_APPROVAL.txt`; none has been applied to production:

- **Verification intake** — adds `verification_intake_approved boolean not null default false`. The effective readiness status, RPC gate, and restrictive Storage insert policy all require this second approval bit, so the legacy `real_document_collection=true` value cannot independently reopen intake after the migration is applied.
- **Safety reports** — adds a staff-only audited RPC. The public wrapper is `SECURITY INVOKER`; the private mutation checks active admin/moderator authorization and writes the audit event in the same transaction.
- **Support tickets** — adds owner-scoped tickets, staff-only internal notes, read-only client table grants, caller-bound RPCs, a per-account rate limit, and staff audit events. Attachments are intentionally unsupported.
- **Account-deletion receipt lookup** — moves the `SECURITY DEFINER` implementation into the non-PostgREST `receipt_api` schema and keeps a narrow public `SECURITY INVOKER` wrapper.

The website server-side flags `MORT_ADMIN_REPORT_REVIEW_ENABLED` and `MORT_SUPPORT_TICKETS_ENABLED` default to false. They must remain unset/false until their matching migrations are applied and independently verified.

## Safe resolution

1. Do not guess or fabricate the missing SQL.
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
