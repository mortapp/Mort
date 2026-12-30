This is MORT SECURITY & TEEN SAFETY ENGINEER. This file lists the source changes on `cursor/security-teen-safety-0509`.

# Changed files and commits

## Commits

- `ddb33727` fix(security): close eligibility bypass and keep minors in the teen role
- Follow-up commit on this branch adds Flutter teen-role enforcement, non-personalized ad eligibility, onboarding compatibility, CI wiring, and these reports.

## Files

- `supabase/migrations/20261230120000_security_teen_safety_completion.sql`
- `supabase/production-baseline-migrations/20261230120000_security_teen_safety_completion.sql`
- `supabase/migrations/20261230133000_ads_consent_and_onboarding_compat.sql`
- `supabase/production-baseline-migrations/20261230133000_ads_consent_and_onboarding_compat.sql`
- `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt`
- `scripts/qa/security-role-guards.sql`
- `scripts/qa/run-security-role-guards.sh`
- `.github/workflows/mort-ci.yml`
- `flutter_mort/lib/core/auth/school_email_policy.dart`
- `flutter_mort/lib/core/widgets/teen_school_email_transfer_gate.dart`
- `flutter_mort/lib/data/services/supabase_service.dart`
- `flutter_mort/lib/features/onboarding/compact_onboarding.dart`
- `flutter_mort/test/school_email_policy_test.dart`
- `flutter_mort/test/teen_school_email_transfer_widget_test.dart`
- `SECURITY_IMPLEMENTATION_REPORT.md`
- `SECURITY_AUDIT_UPDATED.md`
- `SECURITY_TEST_EXECUTION_REPORT.md`
- `SECURITY_CHANGED_FILES_AND_COMMITS.md`
- `SECURITY_BLOCKER_REGISTER.md`
- `SECURITY_DEPLOYMENT_CHECKLIST.md`
- `SECURITY_ROLLBACK_PLAN.md`
- `SECURITY_ACCEPTANCE_REPORT.md`
- `MORT_SECURITY_FINAL_REPORT.md`
