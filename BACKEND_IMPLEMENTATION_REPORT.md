# MORT backend implementation report

Date: 2026-12-23  
Branch: `cursor/backend-stabilize-e0ba`  
Production project: `jxbnrkasktbhtiujkhay`  
No migration was applied to production. No Edge Function was deployed.

## What changed

### Generic migration chain repair

Moved production-only December files out of `supabase/migrations` and into `supabase/production-baseline-migrations`:

- `20261203142405_guardian_optionality_unlink_legacy_consent.sql`
- `20261203143819_fk_indexes_and_guardian_probe_grants.sql`
- `20261204003000_close_verification_intake_until_second_approval.sql`

`scripts/qa/guardian-dec3-contract.test.mjs` now reads the relocated files.

Evidence: `supabase db reset` completed and applied `20261223180000_backend_authorization_stabilization.sql`.

### Generic authorization stabilization

New file: `supabase/migrations/20261223180000_backend_authorization_stabilization.sql`

- `public.is_admin()` now returns `private.has_staff_role(['admin'])`, which requires an active, unblocked staff grant.
- `private.has_marketplace_identity` rejects teens who fail `private.is_minor_teen` (ages 13-17) and grants the admin marketplace bypass only through the staff-role helper.
- `team_hustles` and `team_hustle_members` have RLS enabled. Direct `anon`/`authenticated` table privileges are revoked. Listing remains on `list_team_hustles_v1`.
- Indexes added for `team_hustles.poster_id` and `team_hustle_members(user_id, hustle_id)`.
- `anon` EXECUTE on `get_public_trust_badges(uuid)` is revoked.

Local QA fixtures now insert `private.user_roles` for admin users:

- `scripts/create-local-test-users.mjs`
- `scripts/feature-qa-helpers.mjs`

### Production-shaped pending migration

New file: `supabase/production-baseline-migrations/20261223181000_backend_authorization_stabilization.sql`  
Listed in `PENDING_PRODUCTION_APPROVAL.txt`. The replica runner applies it locally only.

- Creates `private.is_eligible_guardian_of` and `private.teen_blocked_pending_guardian` only when missing. Teen eligibility in those helpers is ages 13-17. Guardians must be 18+ with an active consented link.
- Rebinds `public.is_admin()` when that function exists.
- Revokes PUBLIC/anon EXECUTE on guardian probe functions.
- Keeps `authenticated` EXECUTE on `private.is_fully_consented_guardian`, because `guardian_reads_linked_teen_profiles` calls it. Revoking that grant made profile reads fail on the replica (journeys 46/53, authz 107/108). After the grant was restored, replica results were 53/53 and 108/108.
- Enables RLS on team-hustle tables and revokes anon table access.

### Edge Functions

- `supabase/config.toml`: `verification-provider-event` is `verify_jwt = false`. User-facing Stripe, vault, AI safety, leaked-password, and Play purchase functions are explicitly `verify_jwt = true`.
- `supabase/functions/send-push/index.ts`: requires a Bearer Authorization header in addition to `x-mort-push-secret`. Existing callers already send Authorization (`scripts/qa-send-push-observability.mjs`, `scripts/invoke-send-push.ps1`).
- `supabase/functions/document-vault-access/index.ts`: rejects bodies larger than 8 KiB.

### Test contract repair

`supabase/production-baseline-tests/team_hustle_location_notes_privacy.test.sql` now inserts `review_status = 'approved'`. After staff review, pending hustles are hidden from moderators, so the old fixture could not prove location-note disclosure.

## API contract notes

- Admin clients that relied only on `profiles.role = 'admin'` without a `private.user_roles` grant will lose `is_admin()` access. Staff must be provisioned in `private.user_roles`. This matches the production staff model already used by `has_staff_role`.
- Direct PostgREST reads of `team_hustles` are denied on the generic chain. Clients must use `list_team_hustles_v1`.
- `send-push` now returns 401 when Authorization is missing, even if the invoke secret is present.

## What was not changed

- Production database, Auth settings, Storage, or deployed functions
- Stripe live controls
- Verification intake approval flag
- Support `SUPPORT_SCHEMA_READY`
- Teen age range 13-17
- Deleted project `rakjydmgwwgtdislanbt`
