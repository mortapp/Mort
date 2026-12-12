# MORT Production Readiness — 12 December 2026

Production project: `jxbnrkasktbhtiujkhay` ("mort p"). Test project:
`ckcxakhxqlkhppsxxjhv` ("mort-p-backend-test"). Branch:
`ops/production-readiness-2026-12-12` (contains PR #148 head `23747ba` plus
`origin/main`, so the PR #148 merge conflict is resolved here).

Status key: **DONE** = implemented and verified with the evidence listed.
**OWNER** = cannot be completed from this environment; needs an owner action,
credential, device, paid quota or third-party approval. Nothing marked OWNER
was faked.

Stripe live mode stays **off**. `SUPPORT_SCHEMA_READY` stays **unset** (the
chatbot RPCs such as `support_begin_chat` do not exist in production).
`verification_intake_approved` stays **false** in production.

## 1. Backend and database

| Item | Status | Evidence |
|---|---|---|
| E2E tests: support ticket creation and messaging | DONE | Support port `20261212150316` applied to production. `supabase/production-baseline-tests/dryrun/support_port_test.sql` run against production inside `begin … rollback` (no data kept): create, post, list, replay. |
| Duplicate requests / idempotency | DONE | Same test: replayed `client_request_id` returns the original ticket/message, no duplicates; payload mismatch on replay rejected. |
| Unrelated jobs/applications/contracts/disputes cannot be attached | DONE | Same test: foreign job, application, contract, dispute and foreign Storage object path each rejected. |
| Ticket privacy users vs staff | DONE | Same test: other users, `profiles.role=admin` without a staff-role record, and profile admins cannot read tickets; only assigned/queue staff can. |
| Staff assignment, queue, permissions | DONE | Same test: claim, assign, queue listing, conflict-of-interest block, urgent-queue restriction, internal notes hidden from requester. pg_cron `mort-support-backlog-aging` (every 5 min) succeeding. |
| Evidence attachment access, audit, preservation | DONE | Same test: evidence register/submit, preservation holds, signed-URL access logged; audit rows immutable. `support-evidence-url` v4 requires auth and calls `authorize_support_evidence_url`. |
| Restore and test missing support Edge Functions | DONE | 14 support functions deployed to production (v4) from `origin/main` sources. The 13 chat-dependent `support-*` functions fail closed with `503 support_temporarily_unavailable` plus `support@mortapp.org` until the chatbot schema ships. |
| Validate every support RPC against the schema | DONE | Every RPC the functions call was checked against the production catalog. The chatbot RPCs are confirmed missing, which is why they fail closed. |
| Reconcile migration history with the manifest | DONE | Manifest reconciled against all 157 production ledger rows. Added `20261205045000`, `20261212150316`, `20261212150755`, `20261212151014`, `20261212151454`. The 10 remaining PENDING entries are documented as superseded (`RESOLVED_FROM_PENDING_2026-12-12.md`); `20261205133200` is blocked (`BLOCKED_FROM_PRODUCTION_2026-12-12.md`). The replica fingerprint matches production in CI `production-replica-acceptance`. |

## 2. Security and authorization

| Item | Status | Evidence |
|---|---|---|
| SECURITY DEFINER audit | DONE | All definer functions reviewed. Anonymous `EXECUTE` revoked (`20261212143210..143629`). Advisors show only the expected WARN/INFO findings. |
| Staff permissions use staff-role records | DONE | Staff checks use the authoritative staff-role table. `profiles.role=admin` is rejected in tests (`staffroles_msg_test.sql`, support test). |
| Verification RPC readiness gap | DONE | Hardened verification RPCs are applied. Intake stays closed by flag (fail-closed by design). `job_execution_gate` accepts both `verified` and `approved` (`20261212151454`). |
| Staff verification-status changes audited | DONE | Status changes go only through secure RPCs that write audit rows (`intake_test.sql`). |
| Report-submission context binding | DONE | `reports_test.sql`: evidence from another job's context is rejected. |
| RLS / Storage / anon / authenticated recheck | DONE | CI `production-replica-acceptance` authz suite passed (RLS and Storage adversarial tests). Anonymous grants revoked. |
| Leaked-password protection | DONE (app layer) | The dashboard toggle requires the Pro plan, and the org is on Free. It is enforced instead by the `password-guard` Edge Function (HIBP check that fails closed) plus database attestation triggers. Doing this also fixed a production outage: since 2026-11-26, every password signup was blocked. The web env `MORT_PASSWORD_GUARD_ENABLED=true` is set and mortapp.org is redeployed. Verified: mobile and web signups succeed, while forged attestations and weak or leaked passwords are rejected. |
| Abuse / replay / rate-limit / account-access regressions | DONE | Support rate limits and replay are covered in the support test. The Stripe webhook replay test passed. Password-guard rejection was verified. CI authz suite passed. |

## 3. Stripe and payment integrity (live stays OFF)

| Item | Status | Evidence |
|---|---|---|
| Adversarial tests: guardian-owned Connect | DONE | `stripe_guardian_connect_adversarial_test.sql`: 42/42 pass on the test project (migration and tests inside `begin … rollback`). A negative control with a weakened resolver was caught. |
| Teen→guardian authorization, revocation, reauthorization | DONE | Same suite. |
| Transfer eligibility vs changed/revoked guardians | DONE | Same suite. |
| Payment, refund, dispute, payout failure paths | DONE | Deno suite (106 tests) covers `payment_failed`, `refund.failed`, `payout.failed` and dispute handlers. |
| Webhook signature + replay protection | DONE | Deno tests cover stale-timestamp replay and tampered bodies. `stripe_webhook_replay_test.sql` confirms duplicates are not reclaimed, payload mismatches are rejected, and the live environment is rejected. |
| No teen-owned Connect path succeeds | DONE | Same adversarial suite. CI `stripe-security-freeze` passed. |
| Hosted Stripe sandbox E2E | OWNER | The repo lacks `QA_*` sandbox secrets, so `stripe-provider-e2e` and `stripe-hosted-regression` cannot run. |

## 4. Website and mobile

| Item | Status | Evidence |
|---|---|---|
| Verify PR #148 / website PR #48 at latest heads | DONE | PR #148 head `23747ba` was merged with `main` on this branch. Website PR #48 head `442855f` is mergeable, with validate and Vercel preview checks green. |
| CI on latest heads | DONE | `MORT CI` run [48992110895](https://github.com/mortapp/Mort/actions/runs/48992110895): all 14 jobs passed, including `production-replica-acceptance`, `disaster-recovery-drill` (backup → destroy → restore → original-password sign-in → post-restore journeys), `backup-restore-drill`, Android APKs and `ios-unsigned-build`. The 4 hosted Stripe jobs were skipped because they need the sandbox secrets. |
| Android QA with separate debug APK | PARTIAL | CI builds `android-device-test-apk` and `android-prod-device-test-apk`. The BrowserStack device runs fail with `BROWSERSTACK_TESTING_TIME_LIMIT_EXHAUSTED`. OWNER: restore the BrowserStack quota. |
| Two-device marketplace/messaging/reporting/payment | OWNER | Needs two physical or cloud devices (BrowserStack quota). |
| iOS source integrity + auth checks | DONE (CI) | CI `ios-release-policy` and `ios-unsigned-build` passed. |
| iOS build/signing + real-device QA | OWNER | Needs Apple signing credentials and a device. |
| Role isolation of teen/adult/guardian/staff dashboards | DONE | Replica authz suite and staff-role tests passed. |

## 5. Production operations

| Item | Status | Evidence |
|---|---|---|
| Support deployment + migration review | DONE | See section 1. |
| Resend email delivery | PARTIAL | Auth logs show `user_confirmation_requested` with status 200 and no send errors. `RESEND_API_KEY` is set in Vercel production. OWNER: confirm the test confirmation emails arrived in the mortapp.help inbox. |
| Logging, alerting, incident response, moderation | DONE (docs + checks) | `MORT_INCIDENT_RESPONSE_PLAN.md`, `MORT_SUPPORT_CHAT_RUNBOOK.md`, `MORT_SENTRY_OWNER_SETUP.md`. Staff moderation queue covered by the support test. OWNER: Sentry DSN/alert routing per the setup doc. |
| Verified production backup | DONE | `MORT Encrypted Backup` run 48991303885 (main) captured the schema snapshot plus feature data (58 tables, 190 rows, SHA-256 `6F0C45C6…BFCD`), encrypted it, and uploaded it with 30-day retention. |
| Restore drill documented | DONE | The real production backup was restored into a disposable local replica in run [48992111885](https://github.com/mortapp/Mort/actions/runs/48992111885): 58 tables and 190 rows, 0 fingerprint mismatches, 0 column drift, 0 orphaned foreign keys. Details are in `docs/operations/MORT_BACKUP_AND_DR_REPORT.md`. |
| Rollback procedures | DONE | `docs/operations/MORT_RELEASE_ROLLBACK_RUNBOOK.md` (web via Vercel promote, mobile, database). |

## Merge gate for PR #148

PR #148 switches the backup workflow to the AES-256-GCM envelope, which
requires `MORT_BACKUP_ENCRYPTION_KEY`. That key is not configured in the
`backend-operations` environment, which currently holds only
`BACKUP_ARCHIVE_PASSPHRASE` and `SUPABASE_DB_PASSWORD`. Before merging:

1. Create the 32-byte key and store it in the environment with documented custody.
2. Add a required reviewer to `backend-operations` (it has no protection rules today).
3. After merging, update `.github/workflows/mort-production-restore-drill.yml` to
   decrypt the GCM envelope with `scripts/decrypt-backup-archive.mjs` (it
   currently decrypts the openssl format that `main` produces).

## Remaining owner actions

1. Restore BrowserStack quota, then rerun the Android/iOS device workflows and the two-device QA.
2. Provide Apple signing credentials for the iOS signed build and real-device QA.
3. Add the Stripe sandbox `QA_*` secrets so the hosted Stripe E2E jobs can run. Live mode stays off until the payment launch review.
4. Confirm receipt of the Resend test emails.
5. Create `MORT_BACKUP_ENCRYPTION_KEY` and add environment reviewers before merging PR #148.
6. Optional: upgrade to Supabase Pro for automatic daily backups/PITR and the dashboard leaked-password toggle.
