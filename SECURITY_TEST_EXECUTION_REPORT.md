This is MORT SECURITY & TEEN SAFETY ENGINEER. This report lists commands executed on 2026-12-30 and the results. Skipped checks are not counted as passes. Historical CI results are not treated as current proof of these fixes.

# Security test execution report

## Environments

| Environment | What it was |
|---|---|
| Generic chain | Isolated Docker Postgres `public.ecr.aws/supabase/postgres:17.6.1.064` on port 55432, with local auth/storage stubs because `supabase start` failed during Realtime migrate |
| Production replica | Separate isolated Docker Postgres on port 55433, loaded from `supabase/production-baseline-recovery` plus applied and pending production-baseline migrations, including this branch |
| Full local Supabase | Time-boxed. `supabase start` with CLI 2.109.0 exited 1 during `Initialising schema` / Realtime migrate |

No hosted Supabase URL was used.

## Commands and results

| Command | Result |
|---|---|
| `timeout 90 supabase start -x studio,imgproxy,mailpit,logflare,vector,supavisor,edge-runtime,postgres-meta` | Exit 1. Realtime migrate connection failure. Not a pass. |
| Generic migration replay with `psql -v ON_ERROR_STOP=1`, excluding `20261203143819` as `supabase/clean-migration-exclusions.txt` does | 321 files applied, including `20261224150000` and later security migrations |
| `psql ... -f scripts/qa/security-role-guards.sql` on generic chain | `security-role-guards PASS`. Notice: `SKIP safety_ping_still_visible absent on this schema` |
| Production dump plus ledger, ACL, config, auth triggers, 67 applied/pending migrations | `REPLICA_MIGRATIONS_OK 67` |
| `psql ... -f scripts/qa/security-role-guards.sql` on replica | `security-role-guards PASS`. Notice: `SKIP ad eligibility RPCs absent on this schema` |
| Server onboarding as authenticated teen `save_my_onboarding_account_v2` | `ok: true`, role `teen`, stored DOB `2011-05-01` |
| Adult `get_ad_eligibility('job_feed','banner')` | `allowed = true`, `request_non_personalized = true` |
| `flutter test test/school_email_policy_test.dart test/teen_school_email_transfer_widget_test.dart test/logout_security_contract_test.dart` | 17 passed |
| `flutter test test/school_email_policy_test.dart test/teen_school_email_transfer_widget_test.dart` after format | Passed |

## What the database tests asserted

- Teen, adult, guardian, and staff sessions cannot rewrite stored DOB.
- Teen session cannot set `guardian_setup_status` even after `set_config('mort.internal_update','true', true)`.
- Anonymous profile update is denied.
- Owner display-name update still works.
- Server role can write `guardian_setup_status`.
- Generic chain: teen and unknown-DOB rewarded ads denied; eligible adult rewarded ads allowed; teen Spark grant denied.
- Adult staff grant allowed; minor staff grant denied.
- Replica: Safety Ping helper refuses a different recipient and allows the signed-in eligible guardian.
- Minor role cannot be changed to Adult.

## Not run

- Hosted QA or production catalog queries
- Device, emulator, or store builds
- Hosted Stripe E2E
- mort-web signed-in dashboard sessions
- Full `flutter test` of every Flutter file
