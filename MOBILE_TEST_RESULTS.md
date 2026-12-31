# MORT Flutter mobile test results

Date: 2026-12-23  
Host: Linux cloud VM  
Flutter: 3.47.2 stable  
Dart: 3.13.2  
Android SDK: 36  
Java for Gradle: OpenJDK 17  

Nothing in this file is claimed unless it was actually run in this session.

## Shared Flutter checks

| Command | Result |
|---|---|
| `flutter pub get` in `flutter_mort` | Succeeded |
| `flutter analyze --no-pub` | No issues found |
| `dart format --output=none --set-exit-if-changed lib test integration_test` | 316 files, 0 changed |
| `flutter test --no-pub` | **640 passed, 2 skipped, 0 failed** |

The two skipped tests are the Google Auth activation checks in `test/google_auth_activation_test.dart`. They run only when `MORT_GOOGLE_AUTH_ACTIVATION_TEST=true`.

New or extended tests that passed:

- Role-pair isolation matrix
- Production table-name contract
- Proof route wiring
- Remote sign-out cache clear
- Adult accept duplicate-tap guard
- Teen job-progress Upload proof CTA

## Android

| Check | Result |
|---|---|
| `flutter doctor` Android toolchain | Pass. SDK 36, licenses accepted |
| `flutter build apk --debug` | **Succeeded**. Artifact: `flutter_mort/build/app/outputs/flutter-apk/app-debug.apk` (203 MB) |
| `flutter build apk --release` | **Failed closed**. Gradle: `Release signing is required. Debug-signing fallback is intentionally disabled.` |
| Android emulator / physical device launch | **Not run**. No emulator or device was attached (`flutter devices` showed Linux and Chrome only) |
| On-device auth, push, camera, location, lifecycle | **Not run** |
| TalkBack / device networking | **Not run** |

Android package identity remains `com.mortapp.mobile`. Debug build verification is compile/package only.

## iOS

| Check | Result |
|---|---|
| `flutter build ios` / Xcode archive | **Not run**. This environment is Linux; iOS builds require macOS |
| iOS simulator or device launch | **Not run** |
| APNs, Sign in with Apple, iOS permission prompts | **Not run** |
| Existing iOS contract tests in `flutter test` | Ran as part of the Linux Flutter suite. Those tests inspect source/plist contracts; they are not an iOS runtime test |

iOS is **not** verified for this change. Do not treat the Android debug APK or Linux widget tests as iOS completion.

## What was not tested

- Live Supabase authentication or marketplace journeys
- Guardian/staff accounts against the hosted project
- Push notification delivery
- Camera proof upload on a device
- Stripe payment sheet
- BrowserStack
- Release-signed AAB/APK
