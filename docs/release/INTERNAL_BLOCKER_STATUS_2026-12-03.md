# Internal blocker status — 3 December 2026

This document records the current MORT release blockers. Production catalog observations are read-only evidence; source migrations listed as pending have **not** been applied by this integration work.

| Item | Current source / production state | Remaining work |
|---|---|---|
| Guardian optionality and privacy | Guardian Mode remains optional, teen-controlled, mutually consented and unlinkable. Migrations `20261203142405` and `20261203143819` are already applied in production. | Complete current-schema hosted Guardian regression; retain per-gig-only approval. |
| Staff role hardening | `20261203150000_harden_staff_role_active_status.sql` is applied in production. The live helper checks active account status and `blocked_until`. | **Production ACL defect:** `private.has_staff_role(public.mort_role[])` is executable only by `postgres`; 21 RLS policies call it. Apply reviewed forward migration `20261204010000_restore_authenticated_staff_role_helper_execute.sql` so `authenticated` can execute it while `anon` remains denied. |
| Verification intake | Owner-applied `20261204003000_close_verification_intake_until_second_approval.sql` is in the live migration ledger. Live `verification_intake_approved=false`; case-insert trigger and restrictive Storage INSERT policy are present. | Keep approval false. Legacy `get_release_mode_status()` and `get_runtime_feature_status()` still report `real_document_collection=true`; database writes are nevertheless blocked. Pending `20261204020000_harden_verification_evidence_account_eligibility.sql` adds account-role/status/age/email confirmation checks before any future approval. |
| Support service | Production has no canonical `support_*` tables/RPCs required by the repository's ticket/chatbot system. Deployed Edge Functions do not include the integration `SUPPORT_SCHEMA_READY` guard and still call absent support authorization contracts. Website `main` still queries missing `support_tickets`. | Keep support disabled. Merge/deploy website PR #48's email/Safety Center fallback; recover and reconcile the canonical support schema/RPC chain before deploying guarded Edge Functions. Do not create a parallel ticket schema or deploy only the `support_internal_authorize()` probe. |
| Safety report review | Source migration `20261203230000_admin_safety_report_review_rpc.sql` adds an authenticated `SECURITY INVOKER` wrapper and a staff-authorized, atomic audit update. | Remains pending. Keep website `MORT_ADMIN_REPORT_REVIEW_ENABLED=false` until applied and independently tested. |
| Account-deletion receipt | Source migration `20261203240000_account_deletion_receipt_invoker_wrapper.sql` moves the SECURITY DEFINER implementation into non-PostgREST `receipt_api` and keeps a narrow public invoker wrapper. | Remains pending. No real deletion request or production apply. |
| Password guard | Client/Edge/source work exists; server password attestation migration remains pending and leaked-password protection is disabled in Supabase Auth. | Complete shipped-client adoption, Vault secret, recovery regression, and enable native leaked-password protection through authorized release process. |
| Account deletion lifecycle | Processor/scheduler infrastructure exists. | Complete populated QA drill for retention, Storage, Auth and restore/cancel behavior. No production deletion. |
| Stripe | Financial controls remain disabled; Connect and under-18 recipient architecture is not approved for live activation. | Keep live payments and payouts disabled pending sandbox evidence and written provider/legal approval. |
| Backups / disaster recovery | Isolated backup/restore tooling and encrypted archives are in source. | Obtain protected credentials/reviewer approval and pass a verified isolated restore; never restore over production. |
| Android / iOS | Existing Android AAB remains untouched. Device QA, signing and store evidence are incomplete. | Complete Android/iOS device QA, signed artifacts, Apple signing/TestFlight and a registered MORT AdMob App ID. |

## Release controls

- No production Supabase migration or function deployment was performed by this integration work.
- No Vercel production deployment or environment-variable change was performed.
- Live Stripe activation, payouts, destructive restore, account deletion and app-store submission remain unauthorized.
- The live release-control row still reports `production_public`, marketplace enabled and `real_document_collection=true`; keep the second verification approval bit false.
- The production migration ledger has 140 applied entries, latest `20261204003000`. The 21 later 2026-11-24 through 2026-11-29 ledger entries still need exact source-to-ledger reconciliation against the pinned baseline. Timestamp/name mismatch alone does not prove SQL source absence.
- The pinned 2026-11-16 replica fingerprint count is reconciled to 163 functions; its aggregate function hash matches the recorded baseline. This does not certify the later production migration history.

## Consolidated review targets

- Mobile/backend: [PR #148](https://github.com/mortapp/Mort/pull/148), draft.
- Website: [PR #48](https://github.com/mortapp/mort-web/pull/48), draft.

Neither PR is production deployment authorization.
