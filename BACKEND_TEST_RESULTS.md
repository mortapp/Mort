# MORT backend test results

Date: 2026-12-23  
Environment: local Docker only. Production was not targeted.  
These results were produced in this pass. Earlier reports were not reused as proof.

## Current results

| Suite | Pass | Fail | Skip |
|---|---:|---:|---:|
| Generic `supabase db reset` through `20261223190000` | 1 | 0 | 0 |
| `scripts/run-issue-70-production-baseline.ps1` | 1 | 0 | 0 |
| Team-hustle privacy SQL on the rebuilt replica | 1 | 0 | 0 |
| Profile eligibility SQL on the rebuilt replica | 1 | 0 | 0 |
| PR #150 migration applied on the replica inside a rolled-back transaction | 1 | 0 | 0 |
| Local QA suites: RLS, smoke, role forgery, public data, applications, lifecycle, marketplace, messaging, guardian, saved jobs, isolation, under-13 | 12 | 0 | 0 |
| `qa-avatar-storage.mjs` owner attach and isolation checks | 1 | 0 | 0 |
| `qa-avatar-storage.mjs` `avatar-url` Edge Function call | 0 | 1 | 0 |
| Teen Spark denial / adult Spark grant / client DOB and guardian-status writes | 4 | 0 | 0 |
| Production replica journeys | 53 | 0 | 0 |
| Production replica authz | 108 | 0 | 0 |
| Production replica password | 45 | 0 | 0 |
| `deno test --node-modules-dir=auto supabase/functions/_tests` | 34 | 0 | 0 |
| Node contract tests listed below | 21 | 0 | 0 |
| `qa-migration-file-encoding.mjs` | 251 files | 0 | 0 |
| `deno check` `google-play-rtdn` | 1 | 0 | 0 |

Node contract tests: `backend-authorization-stabilization`, `play-release-qa-target`, `guardian-dec3-contract`, `staff-role-active-status`.

On 2026-12-30, with the Edge Runtime running and local `SUPPORT_SCHEMA_READY=true`, `qa-avatar-storage.mjs`, `qa-ai-cost-prompt-boundary.mjs`, `qa-ai-safety-edge.mjs`, `qa-support-chatbot.mjs`, and `qa-support-human-operations.mjs` passed. Without that local flag, `support-chat` returned HTTP 503.

A consented teen rewarded-ad RPC check was interrupted when the local stack was stopped. The unconsented teen call returned `allowed: false`. The Spark denial for the teen account returned `rewarded_ads_disabled_for_teens`.

## PR #150 database test

On the rebuilt replica, `guardian_setup_status` UPDATE was temporarily re-granted to match the 2026-11-16 production ACL. PR #150's migration then:

- revoked that grant
- rejected a client `guardian_setup_status` write
- still rejected the write after the grant was restored, with `guardian_setup_status_requires_server`

The transaction was rolled back. `grant_mort_spark_reward` and `get_ad_eligibility` are not present on the production replica, so those parts of the PR #150 migration did not execute there. They were tested on the generic chain after `20261223190000`.

## CI on head `4c24b32d`

| Check | Result |
|---|---|
| stripe-local-regression | Failed on 2026-12-23. The privacy fixture passed. `qa-ai-cost-prompt-boundary.mjs` failed because local `support-chat` returned 503 while `SUPPORT_SCHEMA_READY` was unset. |
| Other required local jobs | Passed |
| stripe-hosted-regression, stripe-provider-e2e | Skipped. Not a pass. |

## CI on previous head `dc6d57b`

| Check | Result |
|---|---|
| stripe-local-regression | Failed. Privacy fixture inserted `review_status` on the Issue #70 baseline, which has no such column. |
| production-replica-acceptance | Passed |
| flutter-authoritative | Passed |
| public-site | Passed |
| expo-reference | Passed |
| stripe-contracts | Passed |
| stripe-security-freeze | Passed |
| android-device-test-apk | Passed |
| android-prod-device-test-apk | Passed |
| stripe-hosted-regression | Skipped. Not a pass. |
| stripe-provider-e2e | Skipped. Not a pass. |

The new head has not finished CI at the time of this local report. Skipped hosted Stripe jobs remain skipped until QA secrets exist.
