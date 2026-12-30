# Mobile test execution report

Date: 2026-12-30  
Host: Linux cloud VM  
Flutter: 3.47.2  
Dart: 3.13.2

Old results from PR #151 are not current proof. These results were produced on this branch.

## Flutter

| Command | Result |
|---|---|
| `flutter analyze --no-pub` | No issues found |
| `flutter test --no-pub` | 679 passed, 0 failed, 0 skipped |

## Local database

PostgreSQL 16 was used because Docker/Supabase local stack was not available.

| Check | Result |
|---|---|
| Apply `20261230180000_mobile_staff_and_financial_history_compat.sql` | Succeeded after `anon`, `authenticated`, and `service_role` existed |
| `admin_moderate_job` reject of an open job | Returned `ok: true`, status `cancelled`, applications closed |
| `admin_moderate_review` approve | Returned `ok: true`, status `approved` |
| `admin_moderate_review` reject | Returned `ok: false`, `review_moderation_action_invalid` |
| `get_my_financial_history_v2` with one caller payment attempt | Returned that row, status `PROCESSING`, no provider identifiers |

This is a contract stub database, not a full production replica.

## Android

| Check | Result |
|---|---|
| Debug APK on the previous stale branch | Built earlier in this session, before the base change. Not current proof for this branch. |
| TCG emulator install | Failed with `PackageManagerInternal.freeStorage` NPE. Not retried; owner asked not to spend long on TCG. |
| KVM emulator | Unavailable. `/dev/kvm` is missing and the CPU has no vmx/svm. |
| GitHub Actions device APK | Not yet run for this new branch. |

## iOS

Not run. This host is Linux. A separate macOS agent may be testing iOS.

## Not tested

- Signed-in QA or production journeys
- Camera, location, push, TalkBack
- Hosted Stripe
- Release-signed AAB
