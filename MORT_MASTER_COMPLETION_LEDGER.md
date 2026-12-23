# MORT Master Completion Ledger

Date: 2026-12-23  
Working branch: `cursor/mort-master-completion-7f87`  
Base line: `ops/production-readiness-2026-12-12` @ `2e536db2789abd775a5d6dff9b7c40c69c448425`  
Production project: `jxbnrkasktbhtiujkhay` (not modified)  
Retired project: `rakjydmgwwgtdislanbt` (not used)

This ledger records engineering status only. It is not launch authorization.

Status labels used below: `VERIFIED COMPLETE`, `IMPLEMENTED BUT UNVERIFIED`, `INCOMPLETE`, `BLOCKED BY ENVIRONMENT`, `BLOCKED BY EXTERNAL APPROVAL`, `AWAITING FOUNDER DECISION`, `NOT APPLICABLE`.

## Readiness figures

| Lane | Status | Notes |
|---|---|---|
| Engineering completion | IMPLEMENTED BUT UNVERIFIED | Pass 2 closed the remaining in-repo gaps: disabled reconciliation schedule, stuck-lease recovery, production `review_payment_dispute`, and guardian-owned payout visibility. Live catalog, hosted Stripe, and device runtime remain outstanding. |
| Launch authorization readiness | BLOCKED BY EXTERNAL APPROVAL | Legal, Stripe live mode, staffing, signing, backup key, and production apply approvals remain unsigned. |

MORT is not production-ready. A successful local test run is not launch approval.

## Pass 2 weighted completion metrics

Scores use the weighted requirements below. Skipped, cancelled, and blocked items earn zero.

| Metric | Score | Basis |
|---|---|---|
| Engineering implementation completion | 94% | 94 of 100 weighted source requirements are implemented. Release signing and store packets remain incomplete (6). |
| Engineering verification completion | 60% | Local Node, Deno, Flutter, adversarial SQL, Stripe baseline SQL, and Pass 2 SQL passed (60). This head's GitHub CI is not yet recorded (10). Emulator/device (15), hosted Stripe (10), and live catalog (5) earned zero. |
| Cross-system integration completion | 65% | All 44 mort-web PR #51 RPC names now exist on the production chain, staff parameter names match, and guardian payout/dispute contracts were repaired (65). Signed-in web dashboard checks (15), web `pending` support status mismatch (10), and unverified Flutter production-name scan remainder (10) earned zero. |
| Operational readiness | 30% | Disabled schedule wiring and existing runbooks (30). Support staffing (20), backup key (15), local Docker replica (15), and device QA (20) earned zero. |
| External launch authorization readiness | 0% | No owner, counsel, Stripe, signing, or production-apply approval is on file. |

### Weighted requirement register

| ID | Requirement | Weight | Implementation | Verification |
|---|---|---|---|---|
| W01 | Dual migration chains preserved | 5 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W02 | Staff role binding | 5 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W03 | Team-hustle RLS | 5 | IMPLEMENTED BUT UNVERIFIED | IMPLEMENTED BUT UNVERIFIED |
| W04 | Teen ages 13-17 | 5 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W05 | `send-push` caller binding | 5 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W06 | Document vault controls | 4 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W07 | Staff `safety_reports` actions | 5 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W08 | Guardian pause contract | 4 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W09 | Ads fail-closed rules | 5 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W10 | Flutter production-flow repairs | 5 | VERIFIED COMPLETE | VERIFIED COMPLETE |
| W11 | Guardian-owned payment lifecycle source | 8 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W12 | Reconciliation schedule, disabled until authorized | 6 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W13 | Stuck webhook lease recovery | 5 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W14 | Production `review_payment_dispute` | 6 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W15 | Guardian-owned payout visibility | 5 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE |
| W16 | Signed release artifacts and store packets | 6 | INCOMPLETE | BLOCKED BY EXTERNAL APPROVAL |
| W17 | Hosted/device/live-catalog confirmation | 16 | IMPLEMENTED BUT UNVERIFIED | BLOCKED BY ENVIRONMENT |

W17 verification weight is split across emulator/device, hosted Stripe, and live catalog in the metric table above.

## System architecture map

| Layer | Source of truth | Notes |
|---|---|---|
| Mobile client | `flutter_mort` | Production package `com.mortapp.mobile`. Expo and `swift_mort` are reference-only. |
| Website | `mortapp/mort-web` | Separate repository. Not modified in this run. |
| Auth / API / DB | Supabase Postgres + Auth + Edge Functions | Dual chains: generic `supabase/migrations` and production `supabase/production-baseline-migrations`. |
| Storage | Supabase Storage | Document vault and support evidence stay grant-scoped. |
| Payments | Stripe Connect, guardian-owned | Live flags remain off. Sandbox/source only. |
| Hosting | Vercel for web | No production deploy from this branch. |

## Dependency map

```
PR #148 integration/mort-single-master-pr-2026-12-03 @ 23747bae
  -> PR #149 ops/production-readiness-2026-12-12 @ 2e536db2
      -> PR #153 cursor/release-candidate-2026-12-ffd0 @ bccbf006
           (merged #150 + #151, safe subset of #152)
      -> PR #154 cursor/stripe-connect-payment-completion-7b94 @ f778d44f
This branch merges #153 and #154 onto #149, then adds remaining P0 repairs.
```

Inspected PR heads on 2026-12-23:

| PR | Head | Base | Role |
|---|---|---|---|
| #148 | `23747baeca55f99c8c705120dffa35124b772b2e` | `main` | Guardian-owned Stripe architecture; still dirty vs `main` |
| #149 | `2e536db2789abd775a5d6dff9b7c40c69c448425` | #148 branch | Ops/production-readiness line used as this run's base |
| #150 | `ee059254e4f39d25d4f697a6c2c79635bdfd87e9` | `main` | Teen ads, DOB/guardian-setup writes, Safety Ping bind |
| #151 | `b3e62ad197ca5065556397eb291e86e4310d6be0` | `main` | Flutter production table/RPC repairs |
| #152 | `4c24b32d53c35ee564a91fd660805cc2d7c3554d` | `main` | Admin staff-role bind, team-hustle RLS, vault/push hardening |
| #153 | `bccbf00635a78256c71ad9b5a871e8ac0f51fe86` | `main` | Prior integration of #150/#151 and safe #152 subset onto #149 |
| #154 | `f778d44ffc1734e3bd77237de0afe064506cb360` | #149 branch | Stripe reversal, reconciliation, baseline schema ports |

Conflicts / duplication found:

- #150/#151/#152 were authored against `main`, which is 869 commits behind the ops line. Direct merge onto `main` would drop ops work.
- #152 relocated `20261204003000` out of the generic chain. That relocation was not taken; the ops chain already replays the file.
- #153 CI `stripe-local-regression` still failed because Edge Functions never received `SUPPORT_SCHEMA_READY`.
- Flutter guardian pause called `set_teen_pause`; production exposes `mort_set_guardian_pause_v1`.
- Dashboard home still mounted banner ads for teens and adults.

Top 5 P0 engineering blockers at baseline:

1. Dual client/backend contracts (`reports` vs `safety_reports`, `identity_verifications` vs `verification_cases`, missing staff RPCs).
2. Admin authorization still sourced from `profiles.role` on the generic chain.
3. Teen rewarded-ad and dashboard-home banner enforcement incomplete on the ops line.
4. Push delivery authorized by shared secret without user/role binding.
5. Production-pending staff/guardian/Stripe SQL not applied; live catalog unverified.

## Master task register

| Task ID | Role | Repo | Priority | Description | Dependencies | Implementation status | Verification status | Evidence | Remaining work |
|---|---|---|---|---|---|---|---|---|---|
| T01 | CTO/TPM | Mort | P0 | Inspect PRs #148-#154 and choose a coherent integration line | none | VERIFIED COMPLETE | VERIFIED COMPLETE | PR heads and merge-bases recorded above | Keep later PRs from diverging |
| T02 | Integration | Mort | P0 | Merge #153 and #154 onto the ops line without discarding working code | T01 | VERIFIED COMPLETE | VERIFIED COMPLETE | Merge commits `52be0856`, `a969c672`; GitHub CI on `f9eb15ac` passed 14 checks | Live catalog confirmation remains separate |
| T03 | Database | Mort | P0 | Keep `private.is_eligible_guardian_of(uuid,uuid)` defined on both chains | T02 | IMPLEMENTED BUT UNVERIFIED | IMPLEMENTED BUT UNVERIFIED | Generic `20261203160000`; production helper already in applied/pending SQL | Live catalog confirmation |
| T04 | Security | Mort | P0 | Bind admin checks to `private.user_roles` / `private.has_staff_role` | T02 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE | Local adversarial SQL: role tamper denied; staff admin retained access | Apply pending `20261223181000` only after owner approval |
| T05 | Security | Mort | P0 | Enable RLS / revoke client writes on `team_hustles` | T02 | IMPLEMENTED BUT UNVERIFIED | IMPLEMENTED BUT UNVERIFIED | Generic `20261223180000`; production pending `20261223181000` | Isolated replica replay of pending production SQL |
| T06 | Teen safety | Mort | P0 | Revalidate teen marketplace ages 13-17 | T02 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE | `private.is_minor_teen`; adversarial age fixture checks | Live catalog confirmation |
| T07 | Security | Mort | P0 | Bind `send-push` to service-role or caller identity, not shared secret alone | none | VERIFIED COMPLETE | VERIFIED COMPLETE | Source + Deno type-check; batch drain requires service role | Deployed function config still unread |
| T08 | Security | Mort | P0 | Document vault request-size and access controls | T02 | VERIFIED COMPLETE | VERIFIED COMPLETE | 413 on oversized body; grant + reviewer bind retained | Hosted vault E2E |
| T09 | Staff ops | Mort | P0 | Staff report status / moderation record against `safety_reports` | T02 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE | Pending `20261223201000`; local SQL staff/teen/adult cases | Owner approval before production apply |
| T10 | Guardian | Mort | P0 | Unify guardian pause across production RPC and Flutter | T09 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE | Flutter prefers `mort_set_guardian_pause_v1`; SQL wrapper `set_teen_pause` | Production apply + device check |
| T11 | Database | Mort | P0 | Keep production-baseline additive files separate from generic migrations | T02 | VERIFIED COMPLETE | VERIFIED COMPLETE | Pending list updated; no migration deleted to force reset | Full generic `supabase start` replay |
| T12 | Mobile | Mort | P0 | Integrate #151 Flutter production-flow repairs | T02 | VERIFIED COMPLETE | VERIFIED COMPLETE | `flutter analyze` clean; `flutter test` 656 passed, 2 skipped | Device/runtime QA |
| T13 | Ads | Mort | P0 | No dashboard home banners; no teen rewarded SDK requests | T12 | VERIFIED COMPLETE | VERIFIED COMPLETE | Home `MortBannerAd` removed; teen rewarded fails closed before `RewardedAd.load` | Device confirmation with ads compiled in |
| T14 | Payments | Mort | P0 | Integrate #154 Stripe Connect completion; live mode stays off | T02 | IMPLEMENTED BUT UNVERIFIED | VERIFIED COMPLETE | Deno 115/115; Stripe SQL 53/53; Pass 2 schedule/recovery SQL PASS | Hosted sandbox E2E; Stripe written approval; enable schedule only after authorization |
| T15 | QA | Mort | P0 | Adversarial authorization tests | T04,T09,T10 | VERIFIED COMPLETE | VERIFIED COMPLETE | `node scripts/qa/run-master-completion-adversarial-sql.mjs` PASS | Hosted multi-user isolation |
| T16 | Release | Mort | P1 | Prepare release artifacts and deployment instructions | T12 | INCOMPLETE | BLOCKED BY ENVIRONMENT | Existing Android AAB left untouched | Signing, iOS, store packets |
| T17 | Web | mort-web | P1 | Cross-repo contract parity with mort-web PR #51 | T09,T14 | IMPLEMENTED BUT UNVERIFIED | IMPLEMENTED BUT UNVERIFIED | 44/44 web RPC names present on production chain after pending `review_payment_dispute` | Signed-in dashboard checks; web `pending` support status is not a production ticket status |
| T18 | Legal | Mort | P0 | Counsel, terms, child-safety contacts | none | INCOMPLETE | BLOCKED BY EXTERNAL APPROVAL | `docs/release/MORT_RELEASE_AUTHORIZATION_2026-12-12.md` | Founder/counsel signatures |
| T19 | Ops | Mort | P0 | Support staffing and `SUPPORT_SCHEMA_READY` | none | INCOMPLETE | BLOCKED BY EXTERNAL APPROVAL | Production flag remains unset | Named staff assignments |
| T20 | Payments | Mort | P0 | Live Stripe enablement | T14 | INCOMPLETE | BLOCKED BY EXTERNAL APPROVAL | Runtime controls remain disabled | A8 payment launch sign-off |

## Verification evidence from this run

Repair commit: `8687db838994a947985885dcb80c13002367d847`  
Parent integration head: `a969c672ac9fb100e5c7930a307f7616c9417ed1`  
CI follow-up: first head `c4763436` failed `flutter-authoritative` (Dart format) and `stripe-local-regression` (`support-evidence-url` never received `SUPPORT_SCHEMA_READY` because local functions load `supabase/functions/.env`). Head `e068669e` passed Flutter and support-evidence, then failed `qa-mutual-reporting` because `submit_safety_report_v2` no longer opened independent incident cases. Head `7d36bac3` opened those cases, then failed `qa-messaging-safety-state-machine` because a `mort_job_status` cast was reintroduced. Head `a50a9631` removed that cast; messaging assertions passed, then QA cleanup failed because `safety_incidents.initial_safety_report_id` now restricts `safety_reports` deletion. Head `21acf6c5` repaired that cleanup order, then `qa-edge-rate-limits` failed because guardian-owned Connect validated `teen_id` before the Stripe runtime gate. Head `14fc292a` restored that fail-closed order, then `qa-stripe-payment-amount-forgery` failed because the QA suite still inspected the retired `stripe_server_prepare_job_payment` path. Head `da32a04a` aligned those suite checks, then `qa-stripe-funding-quote` failed because the fixture still seeded a teen-owned connected account. Head `a2385150` seeded the guardian-owned mapping, then `qa-stripe-observability` failed because ledger reconciliation no longer audited stale lease reclaim. Head `1d24a25d` restored those audit events and the 74-script local regression passed, then the job failed because `stripe-local-regression` never installed Deno. Head `35e79b53` installed Deno: `stripe-local-regression` passed, including 74 Auth/SQL scripts and 115 Deno tests. `ios-unsigned-build` was cancelled after 15 minutes with no `macos-26` runner assigned; the same job passed on `da32a04a`. Head `f9eb15ac` completed GitHub CI with 14 successful checks, 0 failed, and 3 skipped hosted Stripe jobs. Docs-only head `54466858` passed the same runnable checks except `ios-unsigned-build`, which was cancelled after 15 minutes with no `macos-26` runner assigned. Cancelled is not a pass.

| Command | Result |
|---|---|
| `node --test scripts/qa/security-teen-safety-guards.test.mjs scripts/qa/backend-authorization-stabilization.test.mjs scripts/stripe-local-ci.test.mjs scripts/qa/guardian-dec3-contract.test.mjs scripts/qa/stripe-guardian-connect-migration-structure.test.mjs scripts/qa/stripe-guardian-owned-connect-contract.test.mjs` | 53 passed, 0 failed, 0 skipped |
| `deno test --no-config --lock=deno.lock --frozen --node-modules-dir=none --allow-read --allow-env supabase/functions/_tests` | 115 passed, 0 failed |
| `deno check` `send-push` and `document-vault-access` | passed |
| `flutter analyze --no-pub` | no issues |
| `flutter test --no-pub` | 656 passed, 2 skipped, 0 failed. Skipped tests are not counted as passes. |
| `flutter test test/google_auth_activation_test.dart` with closed-test activation defines | 2 passed, 0 skipped, 0 failed |
| `node --test` Pass 2 plus prior source contracts | 66 passed, 0 failed, 0 skipped |
| `node scripts/qa/run-pass2-contract-sql.mjs` | PASS |
| Android emulator / `integration_test/android_native_smoke_test.dart` | BLOCKED BY ENVIRONMENT: no `/dev/kvm`, CPU flags lack `vmx`/`svm`, no Android SDK/AVD, `flutter emulators` found no sources, integration test refused non-Android devices |
| `node scripts/qa/run-master-completion-adversarial-sql.mjs` | PASS |
| `node scripts/qa/run-stripe-production-baseline-sql.mjs` | 53 SQL assertions passed, 0 failed |
| `supabase start` / Docker replica / device runtime | BLOCKED BY ENVIRONMENT: Docker is unavailable on this VM |
| GitHub `stripe-local-regression` on `35e79b53` | PASS: 74 local Auth/SQL scripts; Deno 115 passed, 0 failed |
| GitHub `flutter-authoritative` on `35e79b53` | PASS |
| GitHub `ios-unsigned-build` on `35e79b53` | CANCELLED: no `macos-26` runner assigned. Cancelled is not a pass. |
| GitHub CI on `f9eb15ac` | PASS: 14 successful, 0 failed, 3 skipped. Includes `stripe-local-regression`, `flutter-authoritative`, and `ios-unsigned-build`. Skipped hosted Stripe jobs are not passes. |
| GitHub CI on `54466858` | INCOMPLETE: 13 successful, 0 failed, 3 skipped. `ios-unsigned-build` CANCELLED after 15 minutes with no `macos-26` runner assigned. Cancelled is not a pass. |
| Hosted Stripe jobs | BLOCKED BY ENVIRONMENT: QA secrets absent. Skipped is not a pass. |
| Production catalog / Auth dashboard | BLOCKED BY EXTERNAL APPROVAL: no production credentials used |

## Remaining blockers

1. Owner approval before any pending production-baseline SQL is applied to `jxbnrkasktbhtiujkhay`.
2. Read-only live catalog confirmation of RLS, grants, and staff `private.user_roles`.
3. `MORT_BACKUP_ENCRYPTION_KEY` before merging backup-envelope changes to `main`.
4. Support staffing before `SUPPORT_SCHEMA_READY=true`.
5. Stripe written approval and hosted sandbox E2E before any payment launch.
6. Device, signing, iOS, and store submission.
7. Legal/counsel and child-safety operational contacts.
8. Hosted Stripe sandbox E2E remains skipped until QA secrets are present. Skipped is not a pass.
9. Enable `private.stripe_reconciliation_schedule` only after owner authorization, Vault secret `stripe_reconcile_operations_secret`, and a reviewed function URL.
10. Android emulator testing requires a VM with `/dev/kvm`. This VM cannot boot a trusted emulator.
11. mort-web staff UI can submit support status `pending`; production `support_tickets` does not allow that status.

## Explicit non-actions

- Production `jxbnrkasktbhtiujkhay` was not modified.
- Retired project `rakjydmgwwgtdislanbt` was not used.
- Live Stripe payments were not enabled.
- Existing Android AAB was not replaced.
- No credentials were exposed.
- No security control was disabled.
