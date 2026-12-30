# MORT backend implementation report

Date: 2026-12-23  
Branch: `cursor/backend-stabilize-e0ba`  
Production was not modified.

## Already on this branch

- Relocated the three production-only December migrations out of the generic chain.
- Bound `public.is_admin()` to `private.has_staff_role`.
- Required teen marketplace identity to stay within ages 13-17.
- Enabled RLS and revoked direct table access on generic team-hustle tables.
- Added pending production migration `20261223181000_backend_authorization_stabilization.sql`.
- Declared Edge Function JWT settings, required a Bearer header on `send-push`, and capped `document-vault-access` bodies.

## This pass

### CI fixture repair

`supabase/production-baseline-tests/team_hustle_location_notes_privacy.test.sql` inserts `review_status` only when that column exists. The Issue #70 baseline does not have the column. Later catalogs hide pending hustles, so the fixture still approves the row when the column is present.

Local result: `scripts/run-issue-70-production-baseline.ps1` passed, including the privacy regression.

### Eligibility and teen monetization guards

Generic migration `20261223190000_profile_eligibility_and_teen_ad_guards.sql`:

- Revokes table-level `UPDATE` on `profiles` from `anon` and `authenticated`.
- Re-grants `UPDATE` only on profile display columns. Date of birth, `guardian_setup_status`, role, verification, and avatar moderation stay server-owned.
- Adds trigger `profiles_protect_eligibility_fields`.
- Denies rewarded-ad eligibility and Spark grants for teens, unknown dates of birth, and ages under 18.

Production-shaped pending migration `20261223191000_profile_eligibility_guards.sql`:

- Revokes client `UPDATE` on `guardian_setup_status` and date of birth.
- Adds the same eligibility trigger.
- Binds Safety Ping visibility to the signed-in recipient when the production helper exists.

### Google Play RTDN

`google-play-rtdn` still requires `MORT_GOOGLE_PLAY_RTDN_SECRET`. When `MORT_GOOGLE_PLAY_RTDN_AUDIENCE` is set, the function also verifies a Google OIDC bearer token: RS256 signature, Google issuer, audience, expiry, and optional service-account email. Invalid tokens fail closed with 401. Until the audience secret is configured, the existing shared-secret path remains in force so a deploy does not lock out the current Pub/Sub push subscription.

### QA target selection

`scripts/play-release-qa-helpers.mjs` still defaults to production project `jxbnrkasktbhtiujkhay`. `MORT_QA_TARGET=local` allows only `localhost` or `127.0.0.1`. The deleted project `rakjydmgwwgtdislanbt` is refused. `qa-under-13-block.mjs` then passed against the local stack.

Avatar QA scripts now attach `avatar_path` only. Clients are no longer granted `avatar_moderation_status`.

## Local support runtime for CI

`scripts/local-supabase-start.ps1` writes `SUPPORT_SCHEMA_READY=true` into gitignored `supabase/functions/.env` before `supabase start`. The generic chain already has the support tables. Hosted production stays fail-closed until an owner sets that secret there. Without the local flag, `support-chat` returns 503 and `qa-ai-cost-prompt-boundary.mjs` fails.

## Not changed

Production database, Auth dashboard, deployed functions, Stripe live controls, verification intake, support enablement, teen age range 13-17, and the Android AAB.
