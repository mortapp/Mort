# MORT Security Blockers

**Date:** 2026-12-23

These items could not be verified or completed in this environment. They are blockers to any claim that production security and teen-safety controls currently work.

## Access and environment blockers

| Blocker | Why it blocked verification | Access needed |
|---|---|---|
| Live production Supabase catalog for `jxbnrkasktbhtiujkhay` | RLS, grants, function bodies, and migration history could not be dumped | Read-only database role or a fresh catalog export from backend operations |
| QA Supabase project `ckcxakhxqlkhppsxxjhv` | Hosted regression scripts are scoped to QA secrets that were not present | QA anon key and controlled test personas, without production credentials |
| Hosted Auth dashboard | Email confirmation, leaked-password protection, and Auth rate limits are not stored in migrations | Dashboard read access for the production project |
| Deployed Edge Function settings and secrets | `verify_jwt`, webhook secrets, push invoke secret, and deletion worker secret cannot be confirmed from source | Read-only function config; secret presence only, never secret values |
| Docker / local Supabase | `docker` is unavailable, so migrations could not be replayed and RLS could not be exercised locally | A local Supabase stack or CI job that applies migrations to an isolated database |
| Production backups | Issue #57 remains open; backup secrets are not in this environment | Protected `backend-operations` backup credentials and a successful restore drill |
| Device / store evidence | No physical device, TestFlight, or signed store build was available | Device QA and signed-release certification |
| Independent penetration test | Explicitly still outstanding in prior security reviews | External test against a non-production replica |

## Source-of-truth blockers

| Blocker | Detail |
|---|---|
| Dual migration chains | `supabase/migrations` and `supabase/production-baseline-*` describe different schemas. A passing generic-chain review does not prove production. |
| Pending production approval list | `20261116120000`, `20261116130000`, and `20261121170000` are marked pending. Apply state is unknown. |
| Missing `private.is_eligible_guardian_of` | Called by the Dec 3 production migration and absent from the repository. |
| Stale RLS matrix | `docs/FINAL_RLS_MATRIX.md` describes an older project and 62 tables. |
| Project-ref drift in older docs | Some audits still mention `rakjydmgwwgtdislanbt`. Flutter and current production references use `jxbnrkasktbhtiujkhay`. |
| Related-repo write access unused | `mortapp/mort-web` and `mortapp/mort-workspace` were readable. They were not modified. mort-web still contains a `guardian_setup_status` UPDATE grant. |

## Operational teen-safety blockers

These are already named in repository runbooks and remain open:

- `DESIGNATED_ADULT_CHILD_SAFETY_CONTACT`
- `ADULT_SAFETY_OPERATOR_VERIFICATION_PROCESS`
- No verified NCMEC / legal reporting pipeline
- Public child-safety contact placeholder must be replaced before deployment
- Human moderation and support staffing are not proven by code

Until those exist, MORT must not claim a fully operational child-safety response program.

## What this audit refused to do

- No production attack, exploit PoC, or extension of prior `*exploit*` scripts
- No remote migration apply
- No secret read or rotation
- No weakening of RLS, grants, staff checks, or age gates
- No new collection of identity documents, biometrics, or precise teen location
