# MORT Master Completion Ledger

Date: 2026-12-24
Working branch: `cursor/mort-master-completion-7f87`
Base line: `ops/production-readiness-2026-12-12` @ `2e536db2789abd775a5d6dff9b7c40c69c448425`
Production project: `jxbnrkasktbhtiujkhay` (not modified)
Retired project: `rakjydmgwwgtdislanbt` (not used)

This ledger records engineering status only. It is not launch authorization.

Pass 3 status enum: `NOT_STARTED`, `IN_PROGRESS`, `IMPLEMENTED_UNVERIFIED`, `VERIFIED`, `BLOCKED_BY_ENVIRONMENT`, `BLOCKED_BY_EXTERNAL_APPROVAL`, `BLOCKED_BY_OWNER_AUTHORIZATION`, `NOT_APPLICABLE`.

## Readiness figures

| Lane | Status | Notes |
|---|---|---|
| Engineering completion | IMPLEMENTED_UNVERIFIED | Pass 3 closed the iOS runner label, unskipped Flutter Google Auth tests, built a debug APK, and added production `reports` / `user_ad_preferences` contracts. Live catalog, hosted Stripe, emulator, and owner apply remain outstanding. |
| Launch authorization readiness | BLOCKED_BY_EXTERNAL_APPROVAL | Legal, Stripe live mode, staffing, signing, backup key, and production apply approvals remain unsigned. |

MORT is not production-ready. A successful local test run is not launch approval.

## Pass 3 weighted completion metrics

Skipped, cancelled, and blocked items earn zero.

| Metric | Score | Math |
|---|---|---|
| Engineering implementation completion | 97% | 97/100. Signed store packets remain incomplete (3). |
| Engineering verification completion | 60% | Local suites, Pass 3 SQL, and local DR (60). New-head CI (10), emulator (15), hosted Stripe (10), and live catalog (5) earn zero until those runs exist. |
| Cross-system integration completion | 75% | Web RPC names, `reports` view, ad-preference table, dispute and payout contracts (75). Signed-in dashboard checks (15) and web `pending` support status (10) earn zero. |
| Operational readiness | 45% | Local dump/restore, runbooks, and disabled schedule (45). Staffing (20), backup key (15), Docker replica on this VM (10), and device QA (10) earn zero. |
| External launch authorization readiness | 0% | 0/100. No owner, counsel, Stripe, signing, or production-apply approval is on file. |

### Weighted requirement register

| ID | Requirement | Weight | Implementation | Verification |
|---|---|---|---|---|
| P3-01 | Dual migration chains and prior P0 repairs | 40 | VERIFIED | VERIFIED |
| P3-02 | Stripe lifecycle, schedule, lease recovery | 15 | IMPLEMENTED_UNVERIFIED | VERIFIED |
| P3-03 | mort-web reports view and adult ad preferences | 12 | IMPLEMENTED_UNVERIFIED | VERIFIED |
| P3-04 | iOS CI runner label `macos-15` | 5 | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED |
| P3-05 | Flutter Google Auth tests unskipped | 5 | VERIFIED | VERIFIED |
| P3-06 | Debug APK without replacing the AAB | 5 | VERIFIED | VERIFIED |
| P3-07 | Operations runbooks and local DR drill | 8 | VERIFIED | VERIFIED |
| P3-08 | Ads, RLS, and Stripe regression suites | 7 | VERIFIED | VERIFIED |
| P3-09 | Signed release artifacts and store packets | 3 | NOT_STARTED | BLOCKED_BY_EXTERNAL_APPROVAL |

## System architecture map

| Layer | Source of truth | Notes |
|---|---|---|
| Mobile client | `flutter_mort` | Production package `com.mortapp.mobile`. Expo and `swift_mort` are reference-only. |
| Website | `mortapp/mort-web` | Separate repository. Not modified in this run. |
| Auth / API / DB | Supabase Postgres + Auth + Edge Functions | Dual chains: generic `supabase/migrations` and production `supabase/production-baseline-migrations`. |
| Storage | Supabase Storage | Document vault and support evidence stay grant-scoped. |
| Payments | Stripe Connect, guardian-owned | Live flags remain off. Sandbox/source only. |
| Hosting | Vercel for web | No production deploy from this branch. |

## Master task register

| Task ID | Role | Repo | Priority | Description | Implementation status | Verification status | Evidence | Remaining work |
|---|---|---|---|---|---|---|---|---|
| T01 | CTO/TPM | Mort | P0 | Inspect and integrate PRs #148-#154 | VERIFIED | VERIFIED | Prior merge commits | Keep later PRs from diverging |
| T02 | Security | Mort | P0 | Staff roles, RLS, age, push, vault | IMPLEMENTED_UNVERIFIED | VERIFIED | Local adversarial SQL PASS | Live catalog confirmation |
| T03 | Staff ops | Mort | P0 | `safety_reports` staff actions and web `reports` view | IMPLEMENTED_UNVERIFIED | VERIFIED | Pending `20261224010000`; Pass 3 SQL PASS | Owner approval before production apply |
| T04 | Ads | Mort | P0 | No home banners; teen rewarded fail-closed; adult opt-out store | IMPLEMENTED_UNVERIFIED | VERIFIED | Source tests; adult-only preference RLS | Device confirmation |
| T05 | Payments | Mort | P0 | Guardian-owned Connect; live mode off | IMPLEMENTED_UNVERIFIED | VERIFIED | Deno and Stripe SQL | Hosted sandbox E2E |
| T06 | Mobile | Mort | P0 | Flutter repairs and unskipped Google Auth tests | VERIFIED | VERIFIED | `flutter test` 658 passed, 0 skipped | Device/runtime QA |
| T07 | Release | Mort | P1 | Debug APK; existing AAB untouched | VERIFIED | VERIFIED | `app-debug.apk` 213078850 bytes | Signing and store packets |
| T08 | Web | mort-web | P1 | PR #51 contract parity | IMPLEMENTED_UNVERIFIED | VERIFIED | Pass 3 contract tests | Signed-in dashboard checks |
| T09 | Ops | Mort | P0 | Runbooks, local DR, support gate | VERIFIED | VERIFIED | `run-pass3-local-dr.mjs` PASS | Staffing and backup key |
| T10 | iOS | Mort | P1 | Unsigned iOS CI on `macos-15` with Xcode 26.3 | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | Head `218f9b82` started on `macos-15` and failed because default Xcode 16.4 lacks `allowsNumberPadPopover` | CI result after selecting Xcode 26.3 |
| T11 | Legal | Mort | P0 | Counsel and child-safety contacts | NOT_STARTED | BLOCKED_BY_EXTERNAL_APPROVAL | Release authorization docs | Founder/counsel signatures |
| T12 | Payments | Mort | P0 | Live Stripe enablement | NOT_STARTED | BLOCKED_BY_EXTERNAL_APPROVAL | Runtime controls remain disabled | Written Stripe approval |

## Verification evidence from Pass 3

| Command | Result |
|---|---|
| `node --test scripts/qa/pass3-web-contract.test.mjs` | 3 passed, 0 failed, 0 skipped |
| `node scripts/qa/run-pass3-web-contract-sql.mjs` | PASS |
| `node scripts/qa/run-pass3-local-dr.mjs` | PASS: dump_bytes=3675; restored `safety_reports=1`; RLS retained |
| `node scripts/qa/run-master-completion-adversarial-sql.mjs` | PASS |
| `node scripts/qa/run-stripe-production-baseline-sql.mjs` | 53 passed, 0 failed |
| `flutter analyze --no-pub` | no issues |
| `flutter test --no-pub` | 658 passed, 0 skipped, 0 failed |
| `flutter test test/google_auth_activation_test.dart` default profile | 2 passed, 0 skipped |
| `flutter build apk --debug --no-pub` with JDK 17 and Android SDK 37.0 | PASS: `/agent/repos/Mort/flutter_mort/build/app/outputs/flutter-apk/app-debug.apk`, 213078850 bytes |
| Android emulator | BLOCKED_BY_ENVIRONMENT: no `/dev/kvm` |
| Docker replica on this VM | BLOCKED_BY_ENVIRONMENT: Docker unavailable |
| Hosted Stripe jobs | BLOCKED_BY_ENVIRONMENT: QA secrets absent. Skipped is not a pass. |
| Production catalog | BLOCKED_BY_OWNER_AUTHORIZATION |

## Remaining blockers

1. Owner approval before pending production-baseline SQL is applied to `jxbnrkasktbhtiujkhay`.
2. Read-only live catalog confirmation of RLS, grants, and staff `private.user_roles`.
3. `MORT_BACKUP_ENCRYPTION_KEY` before merging backup-envelope changes to `main`.
4. Support staffing before `SUPPORT_SCHEMA_READY=true`.
5. Stripe written approval and hosted sandbox E2E.
6. Device, signing, iOS store submission, legal, and child-safety contacts.
7. Reconciliation schedule stays disabled until owner authorization.
8. Android emulator requires `/dev/kvm`.
9. mort-web can still submit support status `pending`, which production tickets reject.
10. Pass 3 GitHub CI on `218f9b82` failed `stripe-security-freeze` and `ios-unsigned-build`. Fix head `7ab4d8ff28dd5d724d75b1a2a1815d9e07705158` pins the mort-web inventory in-repo and selects Xcode 26.3. That head is not a CI pass until GitHub finishes.

## Explicit non-actions

- Production `jxbnrkasktbhtiujkhay` was not modified.
- Retired project `rakjydmgwwgtdislanbt` was not used.
- Live Stripe payments were not enabled.
- Existing Android AAB was not replaced.
- `legal.mortapp.org` and public `/safety` were not modified.
- PR #155 was not merged.
- No credentials were exposed.
- No security control was disabled.
