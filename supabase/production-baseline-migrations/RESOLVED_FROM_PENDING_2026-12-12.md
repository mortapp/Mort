# Pending migrations resolved on 2026-12-12

Each was dry-run inside a rolled-back transaction on `jxbnrkasktbhtiujkhay` with assertions (negative control first: tests fail on the unpatched schema), then applied and re-tested. Tests: `../production-baseline-tests/dryrun/`.

| Source | Result |
|---|---|
| `20261122150000_staff_role_active_account.sql` | superseded by applied 20261127001654 + 20261203150000 (live has_staff_role checks active + blocked_until) |
| `20261122154000_support_internal_auth_probe.sql` | superseded by applied 20261205045000_support_authorize_fail_closed |
| `20261203230000_admin_safety_report_review_rpc.sql` | applied 20261212143555 (+staff conflict-of-interest guard) |
| `20261203240000_account_deletion_receipt_invoker_wrapper.sql` | applied 20261212143219 |
| `20261204010000_restore_authenticated_staff_role_helper_execute.sql` | superseded: live ACL already grants authenticated, denies anon (verified 2026-12-12) |
| `20261204020000_harden_verification_evidence_account_eligibility.sql` | applied 20261212143407 |
| `20261204030000_publish_effective_verification_intake_status.sql` | applied 20261212143407 |
| `20261206110000_harden_message_safety_unicode_isolates.sql` | applied 20261212143629 |
| `20261206120000_add_safety_report_reported_category.sql` | applied 20261212143555 |
| `20261206235704_safety_report_common_job_context_binding.sql` | applied 20261212143555 |
| `20261206235800_revoke_anon_execute_authenticated_rpcs.sql` | applied 20261212143210 |
| `20261207180500_mort_current_staff_roles_rpc.sql` | applied 20261212143629 |
