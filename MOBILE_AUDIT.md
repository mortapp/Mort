# MORT Flutter mobile audit

Date: 2026-12-23  
Client: `flutter_mort`  
Package: `com.mortapp.mobile`  
Version: `0.9.16+111`  
Scope: Flutter production client only. Expo, `swift_mort`, and backend code were inspected for contract truth and were not modified.

This audit inspected routing, auth startup, role guards, teen/adult/guardian/staff screens, repositories, services, and production schema dumps in `supabase/production-baseline-recovery`. Production truth is the hosted project contract captured by that baseline, not the older generic migration chain.

## Confirmed client identity

- `flutter_mort/pubspec.yaml` version `0.9.16+111`
- Android `applicationId` / iOS bundle id `com.mortapp.mobile`
- README and `docs/REPO_ARCHITECTURE.md` name `flutter_mort` as the production client

## Required user experiences

| Role | Experience | Status | Notes |
|---|---|---|---|
| Teen | Registration and school email verification | Exists | `/auth/sign-up`, `/auth/confirm`, `/settings/school-affiliation` |
| Teen | Account setup | Exists | `/onboarding` compact v2 |
| Teen | Gig discovery and details | Exists | `/teen/jobs`, `/teen/jobs/:id` |
| Teen | Applications and assignments | Exists | `/teen/applications` |
| Teen | Active gig management | Exists | `/jobs/progress/:applicationId` |
| Teen | Completion submission | Partial, now wired | Proof screens existed but were not linked from production application/progress UI. Fixed. |
| Teen | Earnings and payout status | Partial | Financial Safety Center exists. Payment history is hard-disabled. Stripe payouts are flag-gated. |
| Teen | Messaging, notifications, profile, settings, safety | Exists | Profile editing remains a production backend blocker |
| Adult | Registration and verification | Partial | Auth exists. Identity provider is fail-closed when disabled. Business verification submissions are not connected. |
| Adult | Dashboard, gig creation/management, applications, assignment | Exists | `/adult/home`, `/adult/post-job`, `/adult/jobs`, `/adult/applicants` |
| Adult | Messaging, reviews, reports, support | Exists | Shared `/messages`, `/reviews/:id`, `/report`, `/support` |
| Guardian | Account, linking, oversight, relationship management | Exists | Invite/accept/unlink and safety pings |
| Guardian | Application approve/decline | Blocked by production RPC | Production `update_my_job_application_status_v3` allowlist is `accepted/shortlisted/rejected/viewed/withdrawn` only |
| Guardian | Payment consent | Not a dedicated guardian flow | Stripe saved-payment consent exists on contracts; no extra guardian financial controls were invented |
| Staff | Dashboards, queues, support, message/job/review moderation | Partial | Several queues pointed at tables absent from production. Reports and verification queues were remapped. |
| Staff | Report status actions, incident queues, job/review RPCs | Backend blockers | Production dump lacks `admin_update_report_status`, `safety_incidents`, `admin_moderate_job`, `admin_moderate_review` |

## Findings

Severity: P0 crash/security/broken core flow, P1 major broken flow, P2 incomplete or misleading UX, P3 polish/hygiene.

### Fixed in this pass

| ID | Severity | Path | Finding | Disposition |
|---|---|---|---|---|
| A1 | P0 | `flutter_mort/lib/core/routing/app_router.dart`, `flutter_mort/lib/data/repositories/safety_repository.dart` | Staff reports queue and user report history queried `reports`. Production table is `safety_reports`. | Fixed |
| A2 | P0 | `flutter_mort/lib/core/routing/app_router.dart`, `flutter_mort/lib/features/admin/admin_moderation_detail_screen.dart` | Verification queues queried `identity_verifications`. Production review pipeline uses `verification_cases`, which the detail screen already loads. | Fixed |
| A3 | P0 | `flutter_mort/lib/features/admin/admin_moderation_detail_screen.dart`, `flutter_mort/lib/data/repositories/admin_repository.dart` | Report detail required `admin_get_moderation_record`, which is absent from the production dump. | Fixed with RPC-first fallback to `safety_reports` |
| A4 | P1 | `flutter_mort/lib/features/jobs/application_screens.dart`, `flutter_mort/lib/features/jobs/job_progress_screen.dart` | Production proof upload/review screens were routed but unreachable from the live application and job-progress flows. Backend `submit_application_proof` / `review_application_proof` exist. | Fixed |
| A5 | P1 | `flutter_mort/lib/core/routing/app_router.dart`, `flutter_mort/lib/features/jobs/teen_job_screens.dart` | `/teen/skills` and `/teen/availability` called legacy onboarding writes that always throw. Empty-feed “Edit interests” opened that dead path. | Fixed by redirecting to `/teen/profile` |
| A6 | P1 | `flutter_mort/lib/app.dart` | Remote sign-out marked the session signed out but did not clear user-scoped Riverpod caches. | Fixed |
| A7 | P2 | `flutter_mort/lib/features/jobs/application_screens.dart`, `flutter_mort/lib/features/jobs/job_progress_screen.dart` | Message actions opened the inbox instead of the application thread when `applicationId` was already on the thread. | Fixed |
| A8 | P2 | `flutter_mort/lib/features/mort_screens.dart` | Teen home hid application-load errors. | Fixed |
| A9 | P2 | `flutter_mort/lib/features/mort_screens.dart`, `flutter_mort/lib/features/teen/teen_profile_screen.dart` | Settings and profile copy promised editing that production cannot persist. | Copy corrected; edit routes remain fail-closed |
| A10 | P2 | `flutter_mort/lib/data/repositories/jobs_repository.dart`, `flutter_mort/lib/data/repositories/reviews_repository.dart` | Poster job list and received reviews were unbounded. | Capped at 100 |

### Left unchanged, with reason

| ID | Severity | Path | Finding | Why left |
|---|---|---|---|---|
| B1 | P0 | `flutter_mort/lib/data/repositories/profile_repository.dart`, `flutter_mort/lib/data/repositories/avatar_repository.dart` | Profile update and avatar persistence always fail. Production dump has no `update_my_profile`. Contract test forbids calling that RPC. | Backend blocker. Enabling the generic-migration RPC would break production. |
| B2 | P0 | `flutter_mort/lib/features/jobs/application_screens.dart`, `flutter_mort/lib/data/repositories/applications_repository.dart` | Guardian approve/decline is read-only. Production v3 RPC does not allow `adult_review` / `guardian_rejected`. | Backend blocker. The generic migration chain has those actions; production does not. |
| B3 | P1 | `flutter_mort/lib/core/routing/app_router.dart` | `/settings/payment-history` is hard-wired unavailable. Production dump has no `get_my_financial_history`. | Backend blocker |
| B4 | P1 | `flutter_mort/lib/core/routing/app_router.dart` | Incident, lawful-request, paywall-event, and action-log queues query tables absent from the production dump (`safety_incidents`, `incident_law_enforcement_requests`, `paywall_events`, `admin_action_logs`). | Backend/schema blocker. Remapping would invent a different product surface. |
| B5 | P1 | `flutter_mort/lib/data/repositories/admin_repository.dart` | Job reject, review approve, report status, and incident updates call RPCs not present in the production dump. | Backend blocker. UI still fail-closes with an error. |
| B6 | P1 | `flutter_mort/lib/core/config/app_config.dart` | Identity verification, marketplace payments, remote push, ads, and IAP default off. | Intentional release gates |
| B7 | P2 | `flutter_mort/lib/core/routing/app_router.dart` | Role isolation is widget-level `GuardedRoute`, not a global GoRouter redirect. Wrong-role users see `WrongRoleScreen` after profile load. | Existing architecture preserved. Role-prefixed routes already declare `requiredRole`. |
| B8 | P2 | `flutter_mort/lib/core/routing/app_router.dart` | `/partner/*` is auth-only. Partner staff RPC fail-closes to an empty assignment screen. | Acceptable fail-closed pattern; no extra partner role exists on `UserRole` |
| B9 | P2 | `flutter_mort/lib/features/guardian/guardian_repository.dart` | `set_teen_pause` and guardian policy RPCs exist in the repository but have no UI. | Not added: product already exposes teen-controlled guardian preferences; extra controls were not invented |
| B10 | P2 | `flutter_mort/lib/core/theme/mort_colors.dart` | Current design system is near-black monochrome with a cool-blue/silver accent, not neon green `#00FF88`. | Existing design system preserved per instruction |
| B11 | P3 | `flutter_mort/lib/features/mort_screens.dart` | Legacy unused screens remain in the large `mort_screens.dart` file. | Dead code, not a runtime path |
| B12 | P3 | `flutter_mort/lib/services/push/push_notification_coordinator.dart` | Push listeners live for process lifetime. Remote push is compile-time disabled by default. | Left; not a crash in the default closed-test profile |

## Role isolation

- Teen/adult/guardian/admin prefixed routes use `GuardedRoute(requiredRole: ...)`.
- `evaluateRouteAccess` rejects a mismatched active role.
- Notification destinations are role-aware and UUID-validated.
- Shared routes (`/messages`, `/safety`, `/settings`, `/jobs/progress/:id`) stay available to any signed-in onboarded role; data access remains a backend/RLS responsibility.
- `/support` and `/legal/*` are intentionally public.

A teen cannot mount `/adult/*`, `/guardian/*`, or `/admin/*` screens. The remaining isolation risk is stale provider cache after a remote sign-out, which this pass now clears.

## Secrets

No service-role keys or hardcoded private credentials were found in `flutter_mort/lib`. Supabase, Firebase, and Sentry values come from compile-time environment defines. Public AdMob defaults remain public identifiers.

## Architecture

The existing Riverpod + GoRouter + repository architecture was preserved. No rewrite was performed.
