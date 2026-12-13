# MORT Release Authorization, Final Configuration Review and Rollback (12 December 2026)

This document is the release gate for production `jxbnrkasktbhtiujkhay`. Each
control below is **ON** in production only after the named owner signs the
authorization table. Nothing in this file was signed by an automated agent.
Engineering evidence is in `PRODUCTION_READINESS_2026-12-12.md` and
`docs/operations/MORT_BACKUP_AND_DR_REPORT.md`.

## 1. Final production configuration review (read on 12 Dec 2026, about 20:30Z)

| Control | Current value | Intended at launch | Notes |
|---|---|---|---|
| `mort_release_control.release_mode` | `production_public` | as is | `maintenance_mode=false`, `public_marketplace_enabled=true` |
| `verification_intake_approved` | **false** | false until the identity provider review is signed | Intake RPCs fail closed |
| `real_document_collection` | true | requires the privacy sign-off below | Intake is still gated by the flag above |
| `stripe_runtime_controls.mode` | **disabled** | disabled until the payment launch sign-off | payments, job funding, transfers, refunds, payouts, connected onboarding, live mode and live-owner approval are all `false` |
| Stripe functions in production | legacy `stripe-assignment-webhook` (returns `503 stripe_disabled`), `stripe-runtime-status` | the marketplace `stripe-webhook` and Connect functions are **not** deployed to production | Deploy them only as part of the payment launch |
| `SUPPORT_SCHEMA_READY` (Edge secret) | **unset**: 13 chatbot functions return `503 support_temporarily_unavailable` | `true` only after staffing is confirmed (section 3) | Schema `20261212201124` applied and verified |
| `SUPPORT_AI_ENABLED` | unset (deterministic answers only) | stays off until `ANTHROPIC_API_KEY`, `SUPPORT_AI_MODEL` and an AI privacy review are in place | Deterministic mode was the mode verified end to end |
| `support-evidence-url` | deployed v4, live, no schema-ready gate | as is | The repo version gates it behind `SUPPORT_SCHEMA_READY`. Redeploying from the repo before the flag is set would disable human-ops evidence links, so keep v4 until the flag flips, then redeploy |
| Password policy | `password-guard` (HIBP, fails closed) plus DB attestation triggers | as is | The dashboard leaked-password toggle needs the Pro plan (advisor WARN accepted) |
| Auth providers | email (confirmation required), Google; SAML and passkeys off | as is | |
| pg_cron | 5 jobs; all runs in the last 24 h succeeded (288 deletion processor, 1440 missed check-ins, 96 age transitions, 96 unverified-poster pause, 65 support backlog) | as is | |
| Security advisors | 1 WARN `authenticated_security_definer_function_executable` (intended, reviewed), 1 WARN leaked-password toggle (plan), 1 INFO `rls_enabled_no_policy` (deny-all by design) | as is | |
| Performance advisors | 1 INFO unindexed FK, 1 INFO unused index | fix post-launch | |
| Backups | weekly public-data backup; production full DR drill (auth included) passing | add a Pro plan for daily backups/PITR if RPO < 7 days is required | |
| Monitoring | `MORT production health` probe every 30 min (once on `main`); Sentry SDK in the app but **no DSN configured** | DSN set in signed builds | Owner action (section 4) |

## 2. Release authorization

Each line is signed by a named human before the corresponding control is
turned on. Store the signed copy with the release record.

| # | Authorization | Unblocks | Owner | Signed / date |
|---|---|---|---|---|
| A1 | Support staffing and moderation coverage confirmed (section 3) | `supabase secrets set SUPPORT_SCHEMA_READY=true --project-ref jxbnrkasktbhtiujkhay`, then redeploy `support-evidence-url` from the repo | Operations owner | |
| A2 | Resend delivery confirmed in the support@, privacy@ and safety@ inboxes (section 4) | Public support contact on app/web | Operations owner | |
| A3 | Monitoring and alerting confirmed: Sentry DSN in signed builds, alert recipients, health-probe failures reaching a human | Store rollout | Engineering owner | |
| A4 | Legal review: Terms, Privacy, Community and Safety pages; minors (13–17) and COPPA position; guardian consent copy | Store rollout | Legal counsel | |
| A5 | Tax review: 1099/W-9 handling for payouts to guardians, platform fee treatment, sales tax on the service fee | Payment launch (A8) | Tax adviser | |
| A6 | Insurance: general liability, cyber, and any marketplace/teen-work coverage | Store rollout and payment launch | Business owner | |
| A7 | Identity provider and document-collection privacy review | `verification_intake_approved=true` | Privacy owner | |
| A8 | Payment launch: hosted Stripe sandbox E2E green (section 5), guardian onboarding/consent verified, live keys provisioned | `stripe_runtime_controls` changes, live mode | Business owner plus engineering owner | |
| A9 | Final go-live | Store submission/public release | Business owner | |

## 3. Support staffing, moderation coverage and escalation

Production today: 3 accounts hold the `admin` staff role, and there are **0**
active `support_staff_assignments` (no support agent, safety reviewer or
manager assignments). Human handoffs would therefore queue with nobody
assigned. The chatbot reports `external_gate_unstaffed` / "Not staffed yet".

Before A1 can be signed:

1. Assign named people through the staff-role RPCs (audited). At minimum: one support manager, one support agent, one safety reviewer.
2. Publish coverage hours. Level 3 (immediate danger) handoffs direct users to 911 and `safety@mortapp.org` at all times. Level 2 safety handoffs need a response target (proposed: 4 h during coverage).
3. Escalation path: agent → safety reviewer → support manager → business owner. CSAM and missing-minor cases follow `MORT_CSAM_RESPONSE_AND_ESCALATION.md` and `MORT_MISSING_MINOR_ESCALATION.md` (NCMEC CyberTipline and law enforcement).
4. Incident response: `MORT_INCIDENT_RESPONSE_PLAN.md`, `MORT_BREACH_NOTIFICATION_CHECKLIST.md`, `MORT_OUTAGE_COMMUNICATION_TEMPLATES.md`.
5. Moderation runbooks: `MORT_MODERATION_OPERATIONS.md`, `MORT_SUPPORT_CHAT_RUNBOOK.md`; reviewer training: `MORT_REVIEWER_TRAINING_CURRICULUM.md`.

## 4. Email delivery and monitoring

DNS (checked 12 Dec via dns.google):

- Inbound: MX `mx00/mx01.ionos.com`, so support@, privacy@ and safety@mortapp.org are IONOS mailboxes. SPF `include:_spf-us.ionos.com ~all`.
- Outbound (Resend): DKIM `resend._domainkey` published; return-path `send.mortapp.org` MX `feedback-smtp.us-east-1.amazonses.com`, SPF `include:amazonses.com`.
- DMARC `p=none` (monitor only). Recommended after a clean week: `p=quarantine` with a `rua` address.

Owner verification for A2: send one message from an outside address to each of
support@, privacy@ and safety@ and confirm receipt and reply. Trigger one auth
confirmation email to a fresh address and confirm it arrives (it is not
marked spam, and DKIM passes in the headers). These checks need inbox access
and cannot be done from CI.

Monitoring:

- `.github/workflows/mort-production-health.yml` probes every 30 minutes: website legal/safety pages, Auth health, Storage, the support assistant's controlled response, and the Stripe webhook's rejection of unsigned requests. A failed run emails repository owners. It was verified locally against production (11/11 PASS). Scheduled runs start once the file is on `main`.
- Sentry: follow `docs/MORT_SENTRY_OWNER_SETUP.md`, then pass `SENTRY_DSN` as a Dart define in signed builds.
- Supabase: enable usage and email alerts in the dashboard for the project owner.

## 5. Stripe hosted validation (blocked on owner secrets)

Fixed in CI on 12 Dec: the hosted jobs targeted the legacy
`stripe-assignment-webhook` URL, which is not deployed on the test project.
The pre-provider gate requires `.../functions/v1/stripe-webhook`, so the jobs
would have failed `test_webhook_endpoint` even with secrets.

Owner steps:

1. On test project `ckcxakhxqlkhppsxxjhv`, set Edge secrets `STRIPE_TEST_SECRET_KEY`, `STRIPE_TEST_PUBLISHABLE_KEY` and `STRIPE_TEST_WEBHOOK_SECRET`, sandbox keys only. Live-named secrets cause the gate to fail.
2. In the Stripe sandbox, create webhook endpoints to `https://ckcxakhxqlkhppsxxjhv.supabase.co/functions/v1/stripe-webhook` (account and Connect events).
3. Add GitHub secrets: `QA_SUPABASE_ANON_KEY`, `QA_SUPABASE_SERVICE_ROLE_KEY`, `QA_SUPABASE_DB_PASSWORD`, `QA_SUPABASE_ACCESS_TOKEN`, `QA_PLAY_REVIEW_TEEN_EMAIL/PASSWORD`, `QA_PLAY_REVIEW_ADULT_EMAIL/PASSWORD` (repository), and `QA_SUPABASE_ACCESS_TOKEN` plus `QA_SUPABASE_DB_PASSWORD` in the `stripe-sandbox-provider` environment.
4. On the **test project only**, set `sandbox_provider_qa_approved=true` (it is false today). Production stays `mode=disabled`.
5. Run `gh workflow run mort-ci.yml --ref <branch> -f run_stripe_hosted_regression=true -f run_stripe_connect_preflight=true -f run_stripe_provider_e2e=true`. The provider E2E covers guardian Connect onboarding, guardian consent, PaymentIntent, transfer to the guardian account, refund and webhook replay.

`stripe-local-regression` (runs on PRs) has a pre-existing failure that is
independent of secrets. In the older `supabase/migrations` dev chain,
`save_job_draft_or_publish` publishes straight to `open` while
`jobs_check2` requires `safety_review_status='approved'`. Production publishes
to `under_review` instead, and production behavior is covered by
`production-replica-acceptance` (passing). The onboarding test bug found first
(`MORT_DOB_IMMUTABLE`) is fixed. Follow-up: port production's review-first
publish flow into the dev chain and its QA helpers.

## 6. Rollback

Procedures: `docs/operations/MORT_RELEASE_ROLLBACK_RUNBOOK.md` (mobile, web,
backend). Feature-specific fast rollbacks, all reversible and non-destructive:

| Feature | Rollback |
|---|---|
| Support chatbot | `supabase secrets unset SUPPORT_SCHEMA_READY --project-ref jxbnrkasktbhtiujkhay`; the 13 functions return to 503 immediately. Tickets and messages are retained |
| Support AI | unset `SUPPORT_AI_ENABLED` (falls back to deterministic answers) |
| Payments | `stripe_runtime_controls` back to `mode=disabled` with all toggles false; the legacy webhook keeps returning `stripe_disabled` |
| Marketplace | `mort_release_control.maintenance_mode=true` |
| Website | Vercel: promote the previous production deployment (`vercel promote <deployment>`) |
| Database change | never a blind down migration: back up (full DR drill), then apply an additive repair migration after a replica dry run |
| Data loss | restore from the latest `mort-full-dr-backup` into a **new** project per `MORT_DISASTER_RECOVERY_RUNBOOK_2026-11-16.md`, then do the auth configuration recovery |

Rollback is authorized by the engineering owner or the business owner. Either
one alone may roll back. Re-enabling requires the original authorization line
to be re-signed.

## Update 2026-12-13

Remaining owner steps for all six open areas, with commands, are in [MORT_OWNER_ACTIONS_2026-12-13.md](MORT_OWNER_ACTIONS_2026-12-13.md). Highlights:

- Owner added the QA Supabase secrets. Provider E2E run 49114603130 is correctly blocked at the pre-provider gate until the Stripe test keys are installed (`scripts/owner/mort-owner-setup-wizard.sh`, steps 1–2).
- The restore drill now decrypts AES-256-GCM backups. The weekly backup fails until `MORT_BACKUP_ENCRYPTION_KEY` is set (wizard step 4).
- Android production builds now require `MORT_SENTRY_DSN`. Before this fix, production builds would have refused to start.
- Staffing SQL (`scripts/owner/assign-support-staff.sql`) is tested on the replica. Production has 0 assignments, so the chatbot stays at 503.
- Production unchanged: Stripe `mode=disabled`, `verification_intake_approved=false`, no `SUPPORT_SCHEMA_READY`.
