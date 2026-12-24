# MORT Security Test Results

**Date:** 2026-12-23  
**Environment:** Cloud Agent workspace for `mortapp/Mort`. No production credentials were loaded. No hosted Supabase project was queried.

This file separates **commands that were run** from **conclusions reached only by reading code**.

## Executed tests and commands

### Passed

| Command | Result |
|---|---|
| `node --test scripts/qa/security-teen-safety-guards.test.mjs scripts/qa/staff-role-active-status.test.mjs scripts/qa/guardian-dec3-contract.test.mjs scripts/qa-guardian-application-reader-api.test.mjs` | 37 passed, 0 failed |
| `node scripts/qa-migration-file-encoding.mjs` | PASS: 253 SQL migrations are UTF-8 without BOM |
| `node --test scripts/backup-envelope.test.mjs scripts/supabase-remote-tls.test.mjs` | 11 passed, 0 failed |
| `node scripts/secret_extraction_scan.mjs` | `{"status":"PASS","files_scanned":2419,"findings":0,"secret_values_printed":false}` |
| `node scripts/qa-production-client-contract.mjs` | Flutter is the sole supported production client; Expo is reference-only |
| `deno test --allow-read supabase/functions/password-guard/password_guard_test.ts supabase/functions/_tests/password_guard_signup_date_of_birth_test.ts` | 19 passed, 0 failed |
| `deno test --allow-read --allow-env --node-modules-dir=auto supabase/functions/_tests/stripe_webhook_verification_test.ts supabase/functions/_tests/stripe_payment_state_test.ts supabase/functions/_tests/stripe_payment_status_test.ts supabase/functions/_tests/stripe_funding_quote_test.ts supabase/functions/_tests/stripe_financial_history_test.ts` | 26 passed, 0 failed |
| `flutter test test/monetization_safety_test.dart test/mort_spark_contract_test.dart test/logout_security_contract_test.dart test/mort_0_9_3_security_contract_test.dart test/production_readiness_contract_test.dart test/screen_security_service_test.dart` | 43 passed, 0 failed |
| `flutter analyze lib/features/ads/data/admob_service.dart lib/features/ads/widgets/mort_rewarded_ad_button.dart lib/features/ads/widgets/mort_spark_section.dart` | No issues found |

Flutter tests used Flutter 3.50.4 / Dart 3.14.4 after `flutter pub get` in `flutter_mort/`. The lockfile was restored afterward so this branch does not carry an unrelated dependency bump.

### Not run

| Command / suite | Why it was not run |
|---|---|
| `scripts/qa-rls.mjs`, `scripts/qa-old-project-rls.mjs`, `scripts/qa-rls-cross-user-exploit.mjs`, `scripts/qa-security-exploit-suite.mjs` | These need a local or hosted Supabase target and, in some cases, are prior attack-style scripts. This task forbids attacking deployed systems and forbids extending those scripts into working exploits. Local Supabase could not start: Docker is unavailable. |
| Remote QA scripts that create users or call hosted RPCs (`qa-under-13-block.mjs`, Stripe hosted suites, support hosted suites) | They target live projects and need service-role or QA secrets. Those secrets were not used. |
| `scripts/audit-db-security-remote.mjs` | Requires production/QA database passwords. |
| Full `flutter test` of all 110 Flutter test files | A representative security/ads/readiness subset was run. The full suite was not required to retest the changed ads files, and time was spent on the security subset plus static review. |
| iOS / Android device tests | No device or emulator farm was available. |
| mort-web `npm test` / production build | Related repo was reviewed read-only through GitHub file contents, not cloned and executed. |

## What the executed tests actually prove

- The new source contracts exist: guardian-setup revoke, DOB revoke, teen rewarded denial, Safety Ping caller bind, verification-provider JWT declaration, Flutter teen rewarded fail-closed behavior.
- Existing staff-role and guardian Dec 3 source contracts still match their migrations.
- Password-guard rejects weak, leaked, and underage signup inputs in unit tests, and fails closed when the leak check is unavailable.
- Stripe webhook verification, payment-state, funding-quote, and financial-history unit tests still pass, including authentication and cross-adult denial cases.
- Flutter safety features remain free in the entitlement unit tests.
- Flutter logout still clears persisted session state.
- The source secret scan found no extractable secret values.

## What was verified by reading code only

These items were **not** executed against a database or device:

- RLS policy predicates and table grants on production `jxbnrkasktbhtiujkhay`
- Whether pending baseline migrations are applied
- Whether `private.is_eligible_guardian_of` exists on the hosted database
- Live `guardian_setup_status` and DOB column grants after 2026-11-16
- Hosted Auth email confirmation, leaked-password protection, and Auth rate limits
- Deployed Edge Function `verify_jwt` flags and secret presence
- Storage bucket public/private flags on the live project
- Cross-user IDOR attempts
- Guardian unlink behavior on live rows
- Message-scanner enforcement on live inserts
- Ad fill, UMP, or ATT behavior
- mort-web runtime authorization against production
- Push, Stripe, RevenueCat, and identity-provider webhook delivery

Prior documents such as `docs/FINAL_RLS_MATRIX.md` and the July adversarial report were treated as historical claims, then compared with current source. They were not treated as fresh production evidence.

## Retest of fixes in this branch

| Fix | Executed retest | Not executed |
|---|---|---|
| Teen rewarded / Spark denial | Flutter unit tests + Node source contract | Live `get_ad_eligibility` RPC |
| Guardian setup / DOB guards | Node source contract | Live PostgREST update as a teen |
| Safety Ping helper bind | Node source contract | Live notification SELECT as two users |
| verification-provider-event config | Node source contract | Deployed function gateway |

Until the new migration is applied to a database and the hosted catalog is re-read, the fixes are **source-complete and locally contract-tested**, not production-verified.
