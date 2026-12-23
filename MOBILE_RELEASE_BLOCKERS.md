# MORT Flutter mobile release blockers

Date: 2026-12-23  
Client: `flutter_mort` `0.9.16+111`

These items still block production testing or store release. Mobile work in this pass did not invent backend capabilities to hide them.

## Platform verification

1. **iOS build and runtime are outstanding.** This session ran on Linux. No Xcode, simulator, or iOS device was available. iOS remains unverified.
2. **Android runtime is outstanding.** A debug APK compiled, but no emulator or physical device was available, so launch, auth, camera, location, notifications, and lifecycle were not exercised on Android either.
3. **Release signing is not configured here.** `flutter build apk --release` failed with `Release signing is required. Debug-signing fallback is intentionally disabled.` Play upload needs the real keystore and `MORT_UPLOAD_*` secrets.

## Production backend gaps

The hosted production contract, as captured by `supabase/production-baseline-recovery`, is missing APIs the Flutter staff/profile/payment surfaces still mention:

- `update_my_profile` — profile edits and avatar persistence stay fail-closed
- Guardian actions on `update_my_job_application_status_v3` — guardians can view approval requests and cannot record approve/decline
- `get_my_financial_history` — payment history screen stays unavailable
- `admin_get_moderation_record`, `admin_update_report_status`, `admin_moderate_job`, `admin_moderate_review`, `admin_update_incident_case`
- Tables `identity_verifications`, `reports`, `safety_incidents`, `business_verifications`, `paywall_events`, `admin_action_logs`, `incident_law_enforcement_requests`

Until those are deployed, staff incident queues, some moderation actions, profile editing, guardian decisions, and payment history cannot be production-tested as complete flows.

## External release gates

- Identity verification provider is not live; intake is additionally gated by `verification_intake_approved`
- Stripe marketplace payments remain disabled pending live-mode approvals
- Remote push is compile-time disabled without Firebase production config
- Legal documents remain attorney-review drafts
- Apple Developer signing / TestFlight distribution is unavailable
- Hosted QA credentials were not present in this environment, so authenticated end-to-end role journeys were not run

## Product surfaces still incomplete after this pass

- Teen/adult profile editing
- Avatar persistence after storage upload
- Guardian application decisions
- Payment history
- Adult business-verification submission
- Staff incident triage against a production incident table
- Dedicated guardian payment-consent workflow beyond existing contract/Stripe saved-payment consent

## Safe to test now, with limits

Closed-test Android debug builds can exercise the repaired proof, messaging, report-history, and staff verification/report queue paths against a backend that matches the production dump. Those journeys still need device runtime evidence and a signed release candidate before store submission.
