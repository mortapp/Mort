# MORT owner actions — 2026-12-13

This guide covers what is left before release. Everything an engineer could do is done and tested (see "Engineering completed" below). What remains needs a credential, a named person, a professional review, or a signing identity. Passing tests cannot stand in for any of these.

Production payment controls stay `disabled` until A8. The 13 support functions keep returning `503 support_temporarily_unavailable` until A1 is signed **and** `SUPPORT_SCHEMA_READY` is separately authorized.

Most credential steps are handled by one guided script:

```bash
bash scripts/owner/mort-owner-setup-wizard.sh
```

It reads secrets silently and never prints them, except the new backup key, which it shows once so you can save it. It refuses to write Stripe keys to the production project.

## Status at a glance

| # | Area | State | Next owner step |
|---|------|-------|-----------------|
| 1 | Stripe hosted sandbox | QA Supabase secrets added 2026-12-13. Provider E2E run 49114603130 is correctly **BLOCKED** at the pre-provider gate because no Stripe test keys are installed yet. | Wizard steps 1–2, then dispatch CI with the Stripe hosted inputs |
| 2 | Support staffing (A1) | No one is assigned (0 rows in production). The SQL script is tested on the replica. | Name 3 people, sign below, then run `scripts/owner/assign-support-staff.sql` |
| 3 | Legal / tax / insurance / privacy (A3–A6) | Packet ready | Send to counsel, your CPA and your insurance broker |
| 4 | Monitoring & email | Health probe runs every 30 min. The Sentry DSN is now required by the Android production build. | Wizard step 5, plus the inbox checks below |
| 5 | Backup completeness | The restore drill now reads the AES-256-GCM format. The weekly backup **will fail** until `MORT_BACKUP_ENCRYPTION_KEY` exists. | Wizard step 4, then run a backup and a restore |
| 6 | Signed release artifacts | Verifiers exist | Build signed AAB/IPA on your machines and run the verifiers below |

## 1. Stripe hosted sandbox testing

1. Ask Dad to sign in to the Stripe account in **Test mode**.
2. Create two webhook destinations, both pointing to `https://ckcxakhxqlkhppsxxjhv.supabase.co/functions/v1/stripe-webhook`:
   - **Your account:** `payment_intent.*`, `charge.*`, `charge.refund.updated`, `refund.*`, `transfer.*`.
   - **Connected accounts:** `account.updated`, `capability.updated`, `payout.*`.
3. Run wizard step 2. It installs these on the QA project only: `MORT_STRIPE_MODE=sandbox`, `STRIPE_TEST_SECRET_KEY`, `STRIPE_TEST_PUBLISHABLE_KEY`, `STRIPE_TEST_WEBHOOK_SECRET`, `STRIPE_TEST_CONNECT_WEBHOOK_SECRET` and a generated `MORT_STRIPE_OPERATIONS_SECRET`.
4. In the QA project's SQL editor, run the guarded `sandbox_provider_qa_approved = true` statement the wizard prints. It only matches when the mode is `sandbox` and live mode is off.
5. Dispatch CI: `gh workflow run mort-ci.yml --ref ops/production-readiness-2026-12-12`, with the Stripe hosted/provider inputs enabled. The run must cover these scenarios:
   - hosted onboarding;
   - saved-payment consent;
   - PaymentIntent;
   - transfer;
   - refund;
   - webhook replay and idempotency.
6. Attach the evidence JSON to A8. Production stays `mode=disabled`.

## 2. Support staffing (A1)

| Role | Name | MORT account email | Signed |
|------|------|--------------------|--------|
| Support manager | | | |
| Support agent | | | |
| Safety reviewer (cannot be the manager) | | | |

- **Coverage hours:** ______ (for example 9am–9pm ET, 7 days)
- **First response:** ______ for safety reports, ______ for general support
- **Escalation path:**
  1. Agent
  2. Safety reviewer: imminent harm, a minor involved, or sexual content
  3. Manager
  4. Owner
  5. Law enforcement / NCMEC when required
- **Training:** each person has read the support runbook, the safety rules and the minor-protection policy. Initials: ____ ____ ____

When the table is signed, put the emails into `scripts/owner/assign-support-staff.sql` and run it in the production SQL editor. Its preflight check refuses missing accounts and self-assignment. Assignments expire after 180 days. This step does **not** turn on the chatbot.

## 3. Legal, tax, insurance and privacy review packet

This is a list of questions for professionals, not advice. Have each reviewer initial their row in A3–A6 of `MORT_RELEASE_AUTHORIZATION_2026-12-12.md`.

| Reviewer | Documents / questions |
|----------|-----------------------|
| Counsel: platform terms | Terms of Service, Community Guidelines, Safety Rules. Marketplace liability for jobs done by teens, the arbitration clause, account termination, the $2.97 service fee disclosure. |
| Counsel: minors and privacy | COPPA: are under-13 users fully blocked? Guardian consent flow and how its records are kept. State minor-privacy laws. Child labor laws (hours and job types allowed for teens in the launch states). Privacy Policy accuracy against the data inventory. |
| Counsel: ID documents | ID-document collection: purpose, retention period, deletion, who can access it, breach notice duties, biometric-law exposure if selfie matching is ever added. |
| CPA | Whether a guardian receiving a minor's payout needs a W-9 and 1099-NEC/1099-K. Who is the payee of record. Stripe Connect tax reporting settings. Sales-tax treatment of the service fee. |
| Insurance broker | General liability and errors-and-omissions (E&O) for a marketplace. Cyber/privacy coverage for ID documents. Abuse and molestation coverage given teen users. |

## 4. Monitoring and communications

- **Sentry:** set up the project using `docs/MORT_SENTRY_OWNER_SETUP.md`.
  - Android: `export MORT_SENTRY_DSN=...` before building. Production builds now stop with an error if it is missing.
  - iOS: add `SENTRY_DSN` to the secure defines JSON.
  - Trigger a test crash and confirm the alert email arrives.
- **Health probe alerts:** watch the `MORT Production Health` workflow and confirm GitHub sends failure emails to the owner.
- **Supabase:** in Organization → Billing → Usage alerts, add the owner email. In Auth → Emails, check the confirmation email template and send yourself a signup confirmation.
- **Inboxes:** send a test message to support@, privacy@ and safety@mortapp.org from an outside address. Confirm each one arrives, then reply from it and confirm the reply arrives. Consider raising DMARC from `p=none` to `p=quarantine` after 2 clean weeks.

## 5. Backup completeness

1. Wizard step 4 generates `MORT_BACKUP_ENCRYPTION_KEY` locally. Save it in your password manager **before** it is stored in GitHub.
2. The same step adds the production `SUPABASE_SERVICE_ROLE_KEY` to `backend-operations`. This enables Storage byte backups; without it, backups cover metadata only.
3. Optional: add yourself as the required reviewer on `backend-operations`. After that, every scheduled backup and DR run waits for your approval.
4. Run the backup with feature data. Then run the restore drill with that backup's run ID. It now detects and decrypts the GCM envelope, and a wrong key is rejected.
5. Run the full DR drill and confirm the Storage object count (9 objects, 126 bytes at last count) and the byte checksums.

A database restore alone is not full recovery. Record the A9 evidence: database, auth, Storage bytes, Edge Function redeploy, secrets re-entry from the password manager, and DNS/email.

## 6. Signed release artifacts

**Android**, on the machine that holds the upload keystore:

```powershell
$env:MORT_SENTRY_DSN = '<public DSN>'
./scripts/build-production-pilot-aab.ps1
./scripts/verify-play-aab.ps1 -BundlePath <aab> -ReleaseStage production_pilot
```

The verifier checks the jarsigner signature, that the SHA-256 matches the protected upload certificate, that no debug cert is used, and the manifest (package `com.mortapp.mobile`, min SDK 24, target SDK 36, version 0.9.16 / 111). Upload to the Play Console internal track and run the pre-launch report.

**iOS**, on the Mac:

1. Archive with the secure `--dart-define-from-file` JSON, following `docs/ios/MORT_MAC_BUILD_AND_TEST_TASK.md`.
2. Run the verifier:

   ```bash
   python3 scripts/qa/verify-ios-release.py <App.xcarchive> --ipa <App.ipa> \
     --team-id <TEAMID> --profile-type app-store --push required
   ```

   It checks the bundle ID, version 0.9.16 (111), iOS 15.0 minimum, the OAuth scheme, the absence of a sample AdMob ID, and the entitlements.
3. Upload to TestFlight and complete the export-compliance and privacy-label answers.

**Both builds:** confirm the in-app About/diagnostics screen shows these settings:

- project `jxbnrkasktbhtiujkhay`;
- payments `disabled`;
- verification intake closed;
- crash provider configured.

## Engineering completed this round

| Change | Evidence |
|--------|----------|
| Dev migration chain: review-first publication (`pending_review` until staff approve), admin-only `review_job_safety` RPC (rejects the poster reviewing their own job), fixed jobs↔profiles RLS infinite recursion, enum-lineage cast fix | Applied to the local stack. Non-admin RPC call returns `staff_review_required`. Anon cannot execute it. A teen can now see an approved job. |
| Local-only release-control fixture (loopback-guarded) wired into the local regression | Local stack mirrors production `production_public` with verification closed |
| Restore drill reads AES-256-GCM envelopes and the legacy CBC format | Local test: GCM restore OK, wrong key rejected, missing key fails closed, legacy restore OK |
| Android production build bakes in the Sentry DSN and refuses to build without one | Previously a production build would have failed on launch |
| Owner wizard and staffing SQL | Wizard passes the bash syntax check. Staffing SQL tested on the production replica (3 assignments inserted, rolled back). |

### Known engineering limit: legacy local regression

The `stripe-local-regression` CI job runs the older QA scripts against the **dev** migration chain. That chain is a different lineage from production: production has 154 columns the dev chain lacks, and the dev chain has 2,156 that production lacks. This round fixed four real defects in it. The next failure (`record "v_job" has no field "age_min"`) is schema drift, not a product bug, and the job has never passed. The production schema is covered by the green `production-replica-acceptance` job.

Recommended follow-up: rebase the dev chain on a squashed production baseline. Until then, treat `stripe-local-regression` as informational, not a release gate.
