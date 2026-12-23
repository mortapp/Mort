# MORT Flutter mobile implementation report

Date: 2026-12-23  
Branch: `cursor/flutter-mobile-production-quality-6c03`  
Client: `flutter_mort` `0.9.16+111` / `com.mortapp.mobile`

## What changed

### Production contract repairs

1. **Safety reports now use `safety_reports`.**  
   `SafetyRepository.listMyReports` and the staff reports queue previously queried `reports`, which is not in the production dump. Activity history now reads `category`.

2. **Staff verification queues now use `verification_cases`.**  
   Production staff review already loaded and decided `verification_cases`. The queues were listing `identity_verifications`, so detail IDs could not match. Filters now use production `verification_type` and `pending` / `needs_review` statuses.

3. **Report detail fail-opens to the production table when the redacted RPC is missing.**  
   `AdminRepository.reportRecord` still tries `admin_get_moderation_record`, then falls back to a staff-readable `safety_reports` row. Report status mutation RPCs were not enabled because they are absent from production.

### Broken flows restored where the production API already exists

4. **Proof submission and review are reachable.**  
   Accepted teen applications and in-progress job execution now link to `/teen/proof/:applicationId`. Adult application and job-progress screens link to `/adult/proof-review/:applicationId`. The upload and review RPCs already exist in production.

5. **Application and job-progress Message actions open the matching thread.**  
   Threads already carry `application_id`. If no thread is visible, the inbox remains the fallback.

6. **Dead teen preference routes no longer call throwing writes.**  
   `/teen/skills` and `/teen/availability` redirect to `/teen/profile`, which already shows saved interests and availability. Empty-feed “Edit interests” uses the same destination.

### Session, error, and copy correctness

7. **Remote sign-out and account switch clear user-scoped providers.**  
   Settings logout already did this. `MortApp` now does the same when auth startup becomes unauthenticated or the signed-in user id changes.

8. **Teen home shows an error and retry when active applications fail to load.**

9. **Profile copy no longer promises production edits that the backend cannot persist.**  
   Edit routes remain fail-closed placeholders.

10. **Poster job and received-review lists are capped at 100 rows.**

11. **Logout invalidation now also drops `missionPilotRepositoryProvider`.**

## Tests added or extended

- `flutter_mort/test/role_isolation_and_production_contract_test.dart`
- `flutter_mort/test/application_detail_screen_test.dart` proof CTAs and duplicate-accept guard
- `flutter_mort/test/job_progress_widget_test.dart` teen proof CTA
- `flutter_mort/test/logout_security_contract_test.dart` remote sign-out cache clear

## Intentionally unchanged

- Flutter architecture, routing style, and design system. The live palette is the existing near-black monochrome system, not a neon-green restyle.
- Profile update / avatar persistence. Production has no `update_my_profile`. The repository and contract test stay fail-closed.
- Guardian application decisions. Production v3 does not accept guardian actions.
- Payment history wiring. Production dump has no financial-history RPC.
- Guardian pause/policy UI. Not added, to avoid inventing oversight controls.
- Incident, legal-request, monetization-event, and action-log queues. Those production tables/RPCs are missing; the screens still fail closed.
- Backend, Expo, and Swift code.
- Feature flags for identity verification, Stripe marketplace payments, remote push, ads, and IAP.

## Backend issues found and not patched

These are backend/schema gaps. The mobile client was not used to paper over them with fake success.

- No production `update_my_profile`
- Production application v3 has no guardian approve/decline
- No production `get_my_financial_history`
- No production `admin_get_moderation_record`, `admin_update_report_status`, `admin_moderate_job`, `admin_moderate_review`, `admin_update_incident_case`
- Production dump lacks `identity_verifications`, `reports`, `safety_incidents`, `business_verifications`, `paywall_events`, `admin_action_logs`, `incident_law_enforcement_requests`
- Identity verification provider, Stripe live mode, legal approval, and signed store distribution remain external gates
