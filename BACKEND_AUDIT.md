# MORT backend audit

Date: 2026-12-23  
Auditor role: lead backend engineer  
Production project: `jxbnrkasktbhtiujkhay`  
Deleted project (not used): `rakjydmgwwgtdislanbt`  
QA project referenced by CI: `ckcxakhxqlkhppsxxjhv`

This audit verifies the current repository. Earlier markdown reports were treated as claims, not evidence.

## Scope inspected

- Architecture: `docs/architecture/MORT_P_PRODUCTION_ARCHITECTURE.md`, `docs/architecture/STRIPE_CONNECT_HOLD_2026-12-03.md`
- Generic chain: `supabase/migrations` (250 files after relocation)
- Production-shaped chain: `supabase/production-baseline-recovery/`, `supabase/production-baseline-migrations/`
- Edge Functions: 43 deployable functions under `supabase/functions/`
- Tests: `scripts/qa-rls.mjs`, `scripts/qa/replica/*`, `supabase/production-baseline-tests/*`, `supabase/functions/_tests/*`
- Config: `supabase/config.toml`, `.github/workflows/mort-ci.yml`, `.github/workflows/mort-db-security-audit.yml`

## Live access

| Target | Result |
|---|---|
| `https://jxbnrkasktbhtiujkhay.supabase.co/auth/v1/health` | Reachable. Unauthenticated request returns `No API key found`. |
| `https://ckcxakhxqlkhppsxxjhv.supabase.co/auth/v1/health` | Reachable. Same unauthenticated response. |
| `rakjydmgwwgtdislanbt.supabase.co` | TLS handshake failed. Treated as deleted. Not used. |
| Database password / service role / access token | Not present in this environment. Live catalog, advisors, and production migration ledger were not queried. |

Production schema comparison therefore used the committed 2026-11-12 recovery dump, the 2026-11-16 ACL/config snapshots, and the local production replica. That is a limitation, recorded in `BACKEND_BLOCKERS.md`.

## Architecture findings

MORT remains a marketplace intermediary. The Flutter client is the production client. Authorization is intended to live in Postgres RLS, SECURITY DEFINER RPCs, and Edge Functions.

Two migration histories exist on purpose:

1. `supabase/migrations` is the generic local/CI chain.
2. `supabase/production-baseline-*` is the production-shaped catalog.

Production is not updated with `supabase db push`. Release notes in `docs/release/SUPPORT_AND_INTAKE_DEPLOY_2026-12-05.md` state that production migration history does not match the generic chain.

## Confirmed defects

### 1. Generic chain could not replay past 2026-12-03

Evidence: local `supabase start` with CLI 2.109.0 applied migrations through `20261115006000`, then failed:

```
Applying migration 20261203142405_guardian_optionality_unlink_legacy_consent.sql...
ERROR: function private.is_eligible_guardian_of(uuid, uuid) does not exist
```

The same file also targets production objects that the generic chain does not have: `guardian_links` as a table, `job_applications` as a table, `notifications.user_id`. `20261203143819` indexes `private.job_execution_events`, which the generic chain stores as `public.job_execution_events`. `20261204003000` alters `public.mort_release_control` and `public.verification_cases`, which the generic chain does not create.

Those three files are production SQL-editor migrations. They were relocated to `supabase/production-baseline-migrations/`.

### 2. `public.is_admin()` trusted `profiles.role`

Last generic definition before this change: `supabase/migrations/202607070001_initial_mort.sql` (`current_profile_role() = 'admin'`). Staff grants live in `private.user_roles`. `private.has_staff_role` was later hardened in `20261203150000_harden_staff_role_active_status.sql` to require an active, unblocked profile. `is_admin()` was not updated, so RLS and storage policies that still call `public.is_admin()` did not use the staff-role table or the block check.

### 3. Generic `team_hustles` tables had no RLS

`supabase/migrations/20261114169900_private_schema_auth_helpers.sql` creates `public.team_hustles` and `public.team_hustle_members` with no `ENABLE ROW LEVEL SECURITY`. Production enabled RLS, then revoked direct authenticated SELECT in `20261114145310_team_hustle_location_notes_privacy.sql`.

### 4. Marketplace identity did not re-check teen ages 13-17

`private.has_marketplace_identity` in `20260718150502_multi_signal_account_trust_foundation.sql` rejects inactive or blocked profiles, then applies trust policy. It did not call `private.is_minor_teen`. The intended teen range remains 13-17 (`profiles_teen_age_range`, team-hustle `age_min`/`age_max` checks).

### 5. Edge Function JWT config gaps

`verification-provider-event/index.ts` documents `Verify JWT: false` because providers authenticate with HMAC. `supabase/config.toml` had no entry, so the platform default would require a JWT. Other user-facing functions also lacked explicit `verify_jwt = true` entries.

`send-push` checked only `x-mort-push-secret`. Gateway JWT was the only bearer check.

`document-vault-access` parsed JSON with no body-size cap.

### 6. Guardian RLS probe execute privilege

Production policy `guardian_reads_linked_teen_profiles` calls `private.is_fully_consented_guardian(id)`. That function must remain executable by `authenticated`, or every profile SELECT fails and linked guardians see zero rows. PUBLIC/anon EXECUTE is the exposure to close. The 2026-11-16 ACL snapshot granted those probes to PUBLIC.

## Areas reviewed with no new confirmed break

- Stripe webhook signature verification and idempotent claim RPCs
- Identity webhook HMAC path
- Account deletion worker secret check
- Password-guard attestation and under-13 rejection (`supabase/functions/_tests/password_guard_signup_date_of_birth_test.ts`)
- Support functions fail closed when `SUPPORT_SCHEMA_READY` is unset
- Teen marketplace age remains 13-17; this change does not widen it
- No `USING (true)` policies in the generic migration text
- No service-role keys were printed or committed

## Residual risks

- Live production catalog was not readable from this environment.
- Unmerged PR #149 contains later production work that is not on `main`.
- `google-play-rtdn` still authenticates with a shared header rather than Google Pub/Sub OIDC.
- Stripe live mode, identity-document intake, and support chat remain gated off by existing release controls.
- Hosted Auth dashboard settings cannot be verified without owner access.
