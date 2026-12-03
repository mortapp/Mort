# Production baseline reconciliation required — 2026-12-03

**Status: BLOCKED. Do not certify the production replica or merge PR #144 on the basis of the current baseline.**

## Evidence

- Authoritative production project: `jxbnrkasktbhtiujkhay`.
- Current production migration ledger: 137 applied migrations, latest `20261203143819`.
- The pinned production baseline dump is dated 2026-11-12, with a separate replay of the 2026-11-13 through 2026-11-15 ledger.
- The live migration ledger contains 21 additional applied migrations dated 2026-11-24 through 2026-11-29 that are not present as SQL files in the current GitHub repository or baseline replay list.
- The production-replica CI fails while replaying the 2026-12-03 guardian migration because `public.account_deletion_requests` is absent from the baseline.
- The production migration ledger shows that the account-deletion request state machine was added by `20261126234738_account_deletion_request_api_and_processor_state`.
- The live guardian eligibility helper was added by `20261127221309_guardian_age_transitions_and_guardian_eligibility_worker`; the 2026-11-12 dump does not contain it.

## Missing applied migration versions

The production ledger lists these post-baseline migrations that must be represented in a refreshed replica:

- `20261124132645` — enable pg_net prerequisite
- `20261124132905` — enable pg_cron prerequisite
- `20261126233017` — adult identity verification gate
- `20261126234508` — disable GraphQL endpoint for client roles
- `20261126234738` — account-deletion request API and processor state
- `20261126235004` — account deletion suspend/restore behavior
- `20261126235532` — account deletion staff queue and alerts
- `20261126235807` — account deletion worker Vault secret
- `20261127001654` — staff role requires active account
- `20261127010040` — poster identity gate for application actions
- `20261127010355` — auto-pause jobs of unverified posters
- `20261127153912` — missed-check-in escalation schema and worker
- `20261127211144` — adult identity verification gate
- `20261127212102` — team-hustle identity verification gate
- `20261127213245` — guardian-safe teen profile RPC
- `20261127221246` — missed-check-in late-completion staff queue fix
- `20261127221309` — guardian age transitions and eligibility worker
- `20261127221316` — guardian-linked teen profile projection
- `20261127221323` — schedule missed-check-in and guardian-age workers
- `20261128174606` — verification applicant message
- `20261129212325` — remove broad guardian profile SELECT and redundant RPC

The two 2026-12-03 migrations are separately recorded in
`APPLIED_PRODUCTION_MIGRATIONS.txt`. The helper reconstruction in that list
only restores one function; it does **not** replace the missing 21 migrations.

## Safe resolution

1. Do not guess or fabricate the missing SQL.
2. Use a protected GitHub environment to generate a fresh schema-only export from the authoritative production project, including the MORT customizations in `public`, `private`, and relevant Supabase-managed schemas.
3. Preserve ACLs, RLS policies, triggers, functions, extensions, and scheduled-job definitions; do not export user rows or evidence contents.
4. Encrypt the schema artifact before storing it as a GitHub artifact or repository snapshot.
5. Restore it into an isolated local Postgres/Supabase replica and run the full journey, RLS, password, guardian, and deletion suites.
6. Keep the current production baseline and the new export versioned so future diffs are auditable.

Supabase's default `db dump` excludes managed schemas such as `auth` and `storage`; it is not sufficient by itself for a full MORT baseline. Use a pg-delta/declarative export or an explicitly scoped schema-only dump that preserves MORT's customizations to those schemas.

## Required protected inputs

- `SUPABASE_DB_PASSWORD`
- `SUPABASE_ACCESS_TOKEN` (for the Supabase CLI/management workflow)
- `MORT_BACKUP_ENCRYPTION_KEY`
- Protected environment reviewer approval

No production data export or production mutation is authorized by this document.
