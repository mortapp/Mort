# MORT production baseline blockers — 2026-12-03

## Production state observed

Read-only inspection of the production Supabase project reported:

- Release mode: `production_public`
- Maintenance mode: `false`
- Public marketplace: `true`
- Real document collection: `true`
- `auth_leaked_password_protection`: disabled
- `public.get_account_deletion_receipt_status(text)`: executable by `anon` and currently `SECURITY DEFINER`
- `public.submit_my_verification_evidence_v1(text,text)`: no independent verification-intake approval check
- The `verification-evidence` Storage insert policy checks the caller's folder but does not independently check the release-control gate

No production row, policy, function, setting, or migration was changed during this inspection.

## Applied migration versions missing from the branch ledger

The production migration history contains the following 21 versions between the 2026-11-16 baseline snapshot and the 2026-12-03 reconciled migrations. They are not represented in the branch's applied/pending migration ledgers, and their exact SQL source must be recovered before a production-shaped replay can be certified.

| Version | Production migration |
|---|---|
| `20261124132645` | `enable_pg_net_for_deletion_scheduler_prerequisite` |
| `20261124132905` | `enable_pg_cron_for_deletion_scheduler_prerequisite` |
| `20261126233017` | `adult_identity_verification_gate_v1` |
| `20261126234508` | `disable_graphql_endpoint_for_client_roles` |
| `20261126234738` | `account_deletion_request_api_and_processor_state` |
| `20261126235004` | `account_deletion_immediate_suspend_and_restore_on_cancel` |
| `20261126235532` | `account_deletion_hardening_staff_queue_and_alerts` |
| `20261126235807` | `account_deletion_worker_vault_secret` |
| `20261127001654` | `staff_role_requires_active_account` |
| `20261127010040` | `require_poster_identity_for_application_actions_and_resume` |
| `20261127010355` | `auto_pause_open_jobs_of_unverified_posters` |
| `20261127153912` | `missed_checkin_escalation_schema_and_worker` |
| `20261127211144` | `add_adult_identity_verification_gate` |
| `20261127212102` | `add_team_hustle_identity_verification_gate` |
| `20261127213245` | `add_guardian_safe_teen_profile_rpc` |
| `20261127221246` | `missed_checkin_late_completion_staff_queue_and_resolution_fix` |
| `20261127221309` | `guardian_age_transitions_and_guardian_eligibility_worker` |
| `20261127221316` | `guardian_linked_teen_profile_projection_v1_function_only` |
| `20261127221323` | `schedule_missed_checkin_and_guardian_age_workers` |
| `20261128174606` | `20261128_verification_applicant_message` |
| `20261129212325` | `remove_broad_guardian_profile_select_and_redundant_rpc` |

Do not invent migration bodies from current table/function names. Recover the original SQL from a protected source or backup, then reconcile it against the live catalog and migration history. Until that is done, the production-replica and disaster-recovery results are not release evidence.

## Remediation sources added to the integration branch

The following SQL sources are queued in `PENDING_PRODUCTION_APPROVAL.txt`; none has been applied to production:

- Verification intake: adds `verification_intake_approved boolean not null default false`. The effective public readiness flag and both the RPC and Storage insert gates require this second approval bit, so the existing legacy `real_document_collection=true` value cannot reopen intake after the migration is applied.
- Safety reports: adds a staff-only, audited RPC. The public wrapper is `SECURITY INVOKER`; the private mutation checks active admin/moderator authorization and writes the audit event in the same transaction.
- Support: adds owner-scoped tickets, staff-only internal notes, read-only client table grants, caller-bound RPCs, a per-account rate limit, and staff audit events. Attachments are intentionally unsupported.
- Account-deletion receipt lookup: moves the `SECURITY DEFINER` implementation into a non-PostgREST schema and keeps a narrow public `SECURITY INVOKER` wrapper for the 64-character receipt token.

The website server-side flags `MORT_ADMIN_REPORT_REVIEW_ENABLED` and `MORT_SUPPORT_TICKETS_ENABLED` default to false. They must remain unset/false until the matching migrations are applied and independently verified.

## External release blockers

1. Recover and reconcile the 21 production migration sources listed above.
2. Rebuild the production-shaped replica and resolve the one-function fingerprint mismatch.
3. Complete the backup/restore migration replay, including the clean-reset role-enum ordering issue.
4. Enable Supabase leaked-password protection after validating the existing custom password guard and recovery flows.
5. Independently approve the verification process before enabling real document collection. The new database approval bit defaults to false; it is not a substitute for that review.
6. Validate support retention, staff response SLA, escalation ownership, and moderation playbook before enabling the support inbox.

No production migration, deployment, payment activation, payout activation, or identity-document collection is authorized by this report.
