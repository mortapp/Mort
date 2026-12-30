This is MORT SECURITY & TEEN SAFETY ENGINEER. This report records the security and teen-safety fixes implemented on `cursor/security-teen-safety-0509`, branched from PR #155 head `7d875a3a`.

# Security implementation report

Date: 2026-12-30
Base: `cursor/mort-master-completion-7f87` at `7d875a3a`
Production project `jxbnrkasktbhtiujkhay` was not contacted for writes. No remote migration, deploy, payment activation, or store submission was performed.

## What PR #155 already contained

Verified in source on the #155 head, not from the PR description alone:

| Finding | Status on #155 before this branch |
|---|---|
| H-01 guardian_setup_status client writes | Source migration `20261223160000` present on generic and pending production chains. Column revoke was later defeated by table-level UPDATE. |
| H-02 DOB client writes | Same migration present. A later DOB immutability trigger also blocked ordinary DOB rewrites. |
| H-03 teen rewarded ads | Generic chain replaced `get_ad_eligibility` and `grant_mort_spark_reward`. Production replica after pending SQL still had neither RPC. |
| H-04 guardian pause split | Flutter calls `mort_set_guardian_pause_v1` first and falls back to `set_teen_pause`. Pending production SQL wraps `set_teen_pause`. |
| H-05 dual schema | Still present. Generic chain uses `dob`/`guardian_connections`; production replica uses `date_of_birth`/`guardian_links`. |
| H-06 missing guardian helper | Recovered on #155 via `20261203160000` and production `20261203142300`. Replica replay created `private.is_eligible_guardian_of`. |
| H-07 pending production migrations | Still pending owner apply. |
| M-02 Safety Ping bind | Present in `20261223160000`. Replica function body binds to `auth.uid()`. |
| M-03 verification webhook JWT | Declared in `supabase/config.toml`. |
| M-05 is_admin vs staff role | #155 generic migration rebinds `is_admin()` to `private.has_staff_role`. |
| M-09 team-hustle RLS | Present on the #155 generic stabilization migration. |
| TS-01 / TS-03 | Same source fixes as H-01 and H-03. |

## Fixed on this branch

1. Closed the `mort.internal_update` client bypass in `protect_profile_eligibility_fields()`. Only `postgres`, `supabase_admin`, and `service_role` skip the trigger.
2. Revoked table-level UPDATE/DELETE/TRUNCATE on `profiles` from client roles and re-granted UPDATE only on non-eligibility columns.
3. Stopped converting ages 13-17 to Adult when the email is not a school email. Onboarding now returns `teen_school_email_required`. Flutter keeps the teen role and blocks save until a school email is used.
4. Staff role checks now require an active account and a stored date of birth of 18 or older.
5. `get_ad_eligibility` always requests non-personalized ads. Client preference toggles are not treated as consent-SDK evidence.
6. Generic onboarding can save a first date of birth again: completion-column compatibility, unambiguous DOB assignment, `state` instead of missing `region`, and a local alias for `private.evaluate_mort_onboarding`.

## Not changed

- Teen age range remains 13-17.
- Ads remain off by default.
- Production apply of pending SQL remains an owner action.
- mort-web still grants `guardian_setup_status` UPDATE in its own migration. That repository was reviewed and not modified from this Mort branch.
