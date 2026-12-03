# Internal blocker status — updated 3 December 2026

This is a source/evidence ledger. It does not itself authorize a production rollout.

| Area | Latest verified state | Remaining gate |
|---|---|---|
| Guardian optionality, legacy consent, unlink cleanup, Safety Ping redaction | Migrations `20261203142405` and `20261203143819` are already applied to production and recorded on `main`. Do not replay them. | Exact current-schema hosted QA regression and independent security review. |
| Staff-role helper | The live schema has no `profiles.blocked_until` column. The helper already requires an authenticated caller, a matching user_roles row, and `profiles.account_status = 'active'`. Production RLS and Storage policies call this helper directly, so `authenticated` EXECUTE must remain granted. | Correct the pending `20261203150000` source migration to match the deployed schema and preserve the RLS grant; run the source and hosted QA tests before any production application. Suspension/ban UI remains deliberately unavailable. |
| Password guard | PR #133 remains open and based on an older main. | Reconcile on current main; exact-head CI; preserve iOS source; prove client rollout before DB enforcement; owner-controlled secret and production rollout. Supabase-native leaked-password protection is separate and plan-limited. |
| Account deletion | Production worker, service RPCs, Vault secret and scheduler exist; current scheduler executions succeeded. No deletion request has been processed in production. | Rebase PR #137, exact-head CI, populated QA deletion drill (legal retention, object deletion, Auth deletion, failure/retry, status receipt). Do not delete real users in production. |
| Stripe Connect / money movement | All production financial controls remain disabled. Production still has the legacy assignment payment functions; Connect and marketplace funding/webhook work remains in drafts. | Sandbox-only provider E2E, signed Connect delivery, complete refund/dispute/reversal/payout reconciliation, written Stripe and counsel decision for under-18 recipients, and separate owner authorization. Never enable live controls as part of QA. |
| Backups / restore | Encrypted backup workflow exists and is approval-gated by `backend-operations`. The current issue says secrets/artifact evidence are not verified. Older backup report references the deleted project and is stale. | Use only production ref `jxbnrkasktbhtiujkhay`; provision protected `SUPABASE_DB_PASSWORD` and `BACKUP_ARCHIVE_PASSPHRASE`; run metadata + encrypted data backup; verify checksum; restore to isolated QA; record retention and recovery owner. Never restore over production. |
| Android / iOS | CI can build QA APKs and unsigned iOS archives; no signed current release plus complete device journeys is evidenced. | Fresh Ramus/BrowserStack real-device journeys; preserve the existing owner Android AAB; generate a separate release candidate; signed iOS IPA, physical iPhone/TestFlight and store disclosures remain external. |
| Email / operations | Website routes and mail contacts exist, but SMTP delivery and staffed response exercises are not proven by source checks. | Verify production Auth SMTP and Resend delivery; test recovery, support, safety escalation and moderator coverage. |

## Production boundaries

- Public marketplace/document flags and live financial flags are distinct. Review both before any pilot.
- Keep the existing Android owner AAB untouched.
- Do not enable real payments, create teen connected accounts, or transfer money until the written provider/legal decision is recorded.
- Do not claim legal, staffing, Apple, Google, Stripe or backup approval without direct evidence.
