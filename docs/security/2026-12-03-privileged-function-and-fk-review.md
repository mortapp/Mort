# Privileged-function and foreign-key review

**Date:** 2026-12-03  
**Database:** production `jxbnrkasktbhtiujkhay`  
**Migrations applied:** `20261203142405`, `20261203143819`  
**Decision:** review recorded. This is not a launch approval.

## Privileged functions

The November advisor count of 82 was every public `SECURITY DEFINER` function executable by `authenticated`. After `mort_set_guardian_consent` had `EXECUTE` revoked, the live count is **81**. Every one of those 81 has `search_path` fixed to empty. None use dynamic SQL.

| Disposition | What was found | Action |
|---|---|---|
| Kept, app API | 76 functions call `auth.uid()` and are the signed-in marketplace, onboarding, messaging, safety, or payment-status API | Not revoked |
| Kept, staff only | `mort_admin_list_users_v1`, `mort_admin_list_account_deletion_requests_v1`, `mort_admin_list_missed_checkin_events_v1` call `has_staff_role` before returning emails or deletion rows | Not revoked |
| Kept, flags only | `get_runtime_feature_status` returns release booleans, not secrets, and is not anonymous | Not revoked |
| Kept, anonymous receipt | `get_account_deletion_receipt_status` requires a 64-character hex receipt, stores only its SHA-256, expires, and returns `{status}` or null. A short value and an unknown receipt both returned null | Not revoked. Brute force of the receipt is not practical |
| Already closed | `mort_set_guardian_consent` | Execute removed from anon, authenticated, and service_role |
| Closed in `20261203143819` | `private.is_guardian_paused` and `private.is_fully_consented_guardian` were executable by `PUBLIC` even though only security-definer functions call them | Execute removed from public, anon, and authenticated. Service role retained |
| Not a defect | `create_team_hustle_v1` allows a verified active adult or an admin. `close_team_hustle_v1` allows the poster or an admin | Left as written |
| Private job helpers | `*_internal` helpers are executable by authenticated and each one checks `auth.uid()` before changing a job | Left callable. They are not anonymous |

`anon` still cannot use the `private` schema. `authenticated` can. That is why the two boolean probes were revoked instead of relying on schema exposure.

## Foreign keys

All 23 uncovered foreign keys from the performance advisor now have a single-column index. The tables were empty or never analyzed, so the indexes do not add meaningful write cost and they cover `ON DELETE RESTRICT`, `CASCADE`, and `SET NULL`.

36 other indexes are reported unused. They were not dropped. This database has not had real marketplace traffic, so an unused index is not evidence it should be removed.

## Legal holds

`private.account_deletion_legal_holds` has row level security and no policies. `anon` and `authenticated` cannot select or insert. Direct `service_role` table privileges are also absent. Holds are read by postgres-owned security-definer deletion functions, including a profile-history lock. There is still no signed-in API to create or release a hold. That is fail-closed, not a finished operations workflow.

## Explicitly not closed

Legal approval, Stripe's written under-18 payout decision, moderator staffing, a signed iOS build, an Android device pass, a populated account-deletion drill, backup restore, and production email delivery are not engineering changes and were not marked done. Stripe runtime controls remain disabled.
