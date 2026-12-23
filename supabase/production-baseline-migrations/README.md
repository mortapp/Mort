# Production-baseline-only migrations

SQL in this directory targets the recovered production migration baseline. It is intentionally outside `supabase/migrations`, which is the separate generic/local chain used by the Stripe and application regression suite.

`20261104182914_issue_70_guardian_application_reader_scope.sql` depends on the exact production `get_my_job_applications(uuid)` definition introduced in production migration `20261028034447_flutter_application_backend_contract`. The archived source is SHA-256 verified by `supabase-production/migration-history.json` in pinned archive commit `05325088dcbb117e5d144828bc613fef5b47777f`.

The baseline archive's SQL file for `20261102040639_restrict_job_application_direct_select` does not match its manifest hash. A read-only query of the production migration ledger recovered its exact `statements` payload: its MD5 is `806bed46eb996e0fed98e87ea9a03f3c`, and the recovered source SHA-256 `d816da845f1c71643a0d577b9629b98b3e8db9c0ed4c3667e8a4e7db7a60cf6d` matches the original manifest. The mismatched archived file and manifest remain untouched. A provenance record and recovered source are in `supabase/production-baseline-recovery/`; the test runner uses the recovered payload only for that version.

Run `scripts/run-issue-70-production-baseline.ps1` to construct a disposable local PostgreSQL baseline from those 73 source migrations, verify every source hash, run a clean migration replay, and then run the focused 33-assertion rollback-only test. The existing `scripts/run-mort-stripe-regression.ps1` CI path invokes this baseline before starting its generic local stack, avoiding port conflicts and keeping the divergent migration chains isolated. It requires Docker. The runner uses no hosted database credentials and never connects to Supabase production or hosted QA. Authenticated PostgREST sessions are not covered by this SQL regression.

Do not move these files into the generic migration chain or apply them to a hosted database without independent review and explicit deployment approval.

## Release-candidate pending files — 2026-12-23

These files are source-only until an owner reviews and applies them through the established production path:

- `20261223160000_teen_ads_profile_and_ping_guards.sql` — teen ad/Spark denial, DOB and guardian-setup write protection, Safety Ping bind
- `20261223181000_backend_authorization_stabilization.sql` — staff-role `is_admin()`, guardian helper repair if missing, team-hustle RLS
- `20261223182000_production_client_contract_compat.sql` — `unblock_user` wrapper and production-shaped `update_my_profile`
- `20261223201000_staff_ops_and_guardian_pause_compat.sql` — production `safety_reports` staff actions and `set_teen_pause` wrapper

The generic local chain keeps `20261204003000_close_verification_intake_until_second_approval.sql` because the ops candidate already replays that file. Do not relocate it off this candidate.


## Production message safety and Realtime — 2026-11-14

The launch migrations are recorded in order:
- `20261114160000_message_safety_scanner_launch.sql`
- `20261114160100_message_safety_normalization_and_moderation_queue.sql`
- `20261114160200_message_safety_private_rls.sql`
- `20261114160300_publish_messaging_realtime.sql`

These migrations were applied to the authoritative production Supabase project on 2026-11-14 and verified against the live catalog. The isolated regression contracts are in `supabase/production-baseline-tests/message_safety_scanner.test.sql` and `message_safety_normalization.test.sql`. Keep these files in the production-baseline chain; do not move them into the generic local migration chain.

- `20261114160400_message_notifications_and_preferences.sql`
- `20261114160500_expand_message_safety_rules.sql`

The notification migration adds the message-recipient notification trigger, the preference RPC contract used by Flutter, and an explicit disabled/unverified remote-push status. Approved messages create generic in-app notifications only for active conversation participants who have message notifications enabled; held or blocked messages do not notify recipients. The Flutter notification repository now queries the production `notifications.user_id` column. The safety expansion adds high-confidence threat, coercion, sensitive-information, exact-address, payment-pressure, and harassment rules.

- `20261114160600_harden_additional_message_safety_patterns.sql` — corrects regex boundary handling for PII requests, payment pressure, and harassment.

## Message scanner Unicode isolate hardening — 2026-12-06 (PENDING)

- `20261206110000_harden_message_safety_unicode_isolates.sql` extends the existing production message scanner normalization to remove bidirectional isolate controls, soft hyphens, combining grapheme joiners, and related format controls.
- Adds a compact-form fallback for sensitive-information requests, payment pressure, and harassment so punctuation or remaining non-ASCII controls inserted inside a trigger phrase cannot defeat the phrase rule.
- Regression coverage extends `message_safety_normalization.test.sql` from 10 to 15 pgTAP assertions, including a bidirectional-isolate insertion inside “send me your home address”.
- This migration is staged in `PENDING_PRODUCTION_APPROVAL.txt` for disposable production-baseline replica QA only. It has **not** been applied to production; deployment requires the separate review and approval already required by this repository.

## Chat attachment authorization and private-table deny-all — 2026-11-14 (relocated 2026-11-14)

- `20261114170000_chat_attachment_authorization.sql`
- `20261114171000_private_tables_explicit_deny_all.sql`

These were originally merged into `supabase/migrations/` by #100. That placement broke the generic local chain: both files reference objects that exist only in the production baseline (for example `private.is_active_user()`, `public.conversation_members`, and the private tables that were never part of the generic chain), so `supabase db reset` failed with `function private.is_active_user() does not exist` and the `stripe-local-regression` CI job failed on every pull request.

They are production-baseline changes — the chat-attachment storage policies and the private-table deny-all policies are live in production — and are now recorded here per the convention above. Do not move them back into the generic migration chain.

## Onboarding activation and staff review boundaries — 2026-11-16 (NOT applied to production)

- `20261116120000_onboarding_activation_and_staff_review_boundaries.sql`

Pending explicit production approval (listed in `PENDING_PRODUCTION_APPROVAL.txt`). Fixes defects reproduced through the public API on the local production replica (`scripts/qa/replica/build-and-test.sh`): pending teens could not skip guardian setup; staff activation did not require completed onboarding or current legal acceptance; guardians could never be activated (so `accept_guardian_invite` was unreachable); `profiles.guardian_setup_status` was client-writable; staff could review their own verification evidence and role requests. Each function is the exact live production body plus a minimal change. Rollback: re-apply the previous bodies from `supabase/production-baseline-recovery/` (ledger + 2026-11-12 baseline), restore `grant update (guardian_setup_status) on public.profiles to authenticated`, and restore the two-value `role_requests_requested_role_check` (only after confirming no `guardian` role requests exist).


## Job execution verification-state gate — 2026-11-21 (NOT applied to production)

- `20261121170000_job_execution_gate_accepts_verified_status.sql` restores the exact production `private.job_execution_gate(uuid,text)` definition to the production-baseline migration chain. The function depends on `public.job_assignments` and other recovered production objects that are deliberately absent from the generic `supabase/migrations` chain.
- It accepts the reviewer-written `verified` state and legacy `approved` for both participants, rejects NULL/other states, preserves every existing execution, contract, safety, incident, dispute, start-window, and funding check, and retains the owner-only SECURITY DEFINER ACL.
- The migration is listed in `PENDING_PRODUCTION_APPROVAL.txt` so the isolated production-replica runner applies it after catalog parity. This is test-only; production deployment still requires separate approval.
- Regression contract: `supabase/production-baseline-tests/job_execution_gate_verified_status.test.sql`.

## Server-enforced password attestation — 2026-11-16 (NOT applied to production)

- `20261116130000_server_enforced_password_attestation.sql`

Pending explicit production approval. Requires the Vault secret `mort_password_attestation_secret` and the `password-guard` Edge Function (same secret in `MORT_PASSWORD_ATTESTATION_SECRET`) to be deployed first, otherwise every password signup/change fails closed. Full design, evidence, deployment order, key rotation, residual risk and rollback: `docs/security/PASSWORD_PROTECTION_2026-11-16.md`.

## 2026-12-03 guardian and staff migrations

The following production-only migrations are deliberately stored here, not in
`supabase/migrations/`, because they depend on the recovered production
baseline schema (including `public.guardian_links` and private staff helpers):

- `20261203142405_guardian_optionality_unlink_legacy_consent.sql` — already
  applied to production.
- `20261203143819_fk_indexes_and_guardian_probe_grants.sql` — already applied
  to production.
- `20261203150000_harden_staff_role_active_status.sql` — pending production
  approval; the replica applies it to test the active-profile staff gate.

`APPLIED_PRODUCTION_MIGRATIONS.txt` is the ordered production-state replay list.
It includes the helper reconstruction (present in live production/QA but absent
from the baseline dump) followed by the two Dec 3 migrations already applied to
production. The replica runner applies this list after catalog parity, then
applies the optional pending list when `PRE_FIX` is not set. This reproduces the
current production state before testing proposed changes. The guardian eligibility helper exists in live production and QA but was missing
from the 2026-11-12 baseline dump. It is reconstructed by
`20261203142300_restore_guardian_eligibility_helper_source_parity.sql` in this
production-baseline chain. Do not add it to the generic local chain.

## Production migration source reconciliation — 2026-12-07

Two sets of production migration source payloads have now been checked read-only against the authoritative live `supabase_migrations.schema_migrations.statements` ledger:

- **27 migrations from 2026-11-13 through 2026-11-15**, replayed by `scripts/qa/replica/build-and-test.sh`. Each recovery file's exact provenance header is removed, then the remaining SQL payload is compared to the ledger. All 27 match; only a single leading or trailing LF normalization is permitted.
- **21 migrations from 2026-11-24 through 2026-11-29**, listed in `APPLIED_PRODUCTION_MIGRATIONS.txt`. All 21 source files match the ledger payloads exactly, allowing only one terminal LF difference.

The per-migration ledger MD5, payload length, source SHA-256, filename, and comparison result for all **48** migrations are recorded in `LEDGER_SOURCE_RECONCILIATION_2026-12-07.json`. `UNRESOLVED_PRODUCTION_MIGRATIONS.txt` contains no unresolved entries.

This closes the **source-recovery** gap only. It does not certify a complete clean production-baseline replay, authenticated PostgREST behavior, hosted QA, or release readiness. The isolated production-replica runner still requires its Docker/Supabase CLI replay and focused pgTAP/API checks to pass before its result can be used as acceptance evidence. Never apply these sources to production without separate review and explicit deployment approval.

## Message safety scanner baseline (2026-11-13)

The following historical production-baseline migrations and SQL regression tests are retained as source evidence, outside the generic local migration chain:

- `20261113150000_message_safety_scanner.sql`
- `20261113170000_message_safety_hardening.sql`
- `20261113180000_message_safety_rls.sql`

The corresponding contracts are in `supabase/production-baseline-tests/message_safety_scanner.test.sql` and `message_safety_normalization.test.sql`. These files do not authorize replay against production; verify the authoritative migration ledger and current schema before any migration operation.


## Password guard staged rollout (2026-11-21)

The password guard source and client contract are included for review. The following migrations remain pending explicit production approval and must be applied only after the required client/Edge Function/Vault secret rollout sequence is verified:

- `20261121200000_password_guard_signup_quota_stage.sql`
- `20261121200100_server_enforced_password_attestation.sql`

Rollback source is retained under `supabase/production-baseline-recovery/20261121200100_password_guard.rollback.sql`. This does not mean the production password guard is deployed or that Supabase-native leaked-password protection is enabled. The exact production baseline is still incomplete; no production apply is authorized by this PR.

## Safety-report reason preservation — 2026-12-06 (PENDING)

- The existing production `safety_reports.category` constraint intentionally remains the eight-value moderation grouping. The app's canonical `safety_report_category` enum contains more specific reasons (for example threats, stalking, child safety, PII requests, impersonation, and weapons).
- `20261206120000_add_safety_report_reported_category.sql` adds a separately constrained `reported_category` field so the server can map into the compatible broad category while preserving the exact reason submitted by the user.
- This additive migration is staged in `PENDING_PRODUCTION_APPROVAL.txt`; it has not been applied to production. Generic clean replay adds the same field before the server-only submit RPC.

