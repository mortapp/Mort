# MORT production privileged RPC review — 2026-12-14

## Scope and status

This is an incremental, read-only authorization review of production Supabase project `jxbnrkasktbhtiujkhay` performed on 2026-12-14. It records catalog and function-body evidence gathered through Supabase SQL access. No production migration, function, setting, row, Storage object, or account was changed.

This document is not a complete certification. The live catalog contains 155 `SECURITY DEFINER` functions in `public`; the individually reviewed set below is a small, risk-selected subset. The remaining functions still require review, and the hosted role-isolation/API tests are not replaced by source or catalog inspection.

## Catalog and advisor evidence

The read-only `pg_proc` snapshot found:

- 155 `public` `SECURITY DEFINER` functions.
- 0 executable by `anon`; 126 executable by `authenticated`.
- All 155 have an explicit `search_path` function setting.
- Supabase Security Advisor returned three lint categories: 21 RLS-enabled tables without policies (INFO), 126 signed-in-executable `SECURITY DEFINER` functions (WARN), and leaked-password protection disabled (WARN).

The authenticated-executable warning describes callable privileged routines; it does not establish a data leak by itself. Authorization must be checked in each function body and through role-specific requests. The leaked-password setting is a hosted Auth configuration item and remains unresolved here; changing production Auth configuration needs owner/release coordination and signup regression coverage.

### Isolated QA parity finding

A separate read-only advisor check on QA project `ckcxakhxqlkhppsxxjhv` found 7 anonymous-executable public `SECURITY DEFINER` functions and 105 authenticated-executable ones. QA's latest recorded migration is `20261209120548`; it does not include the source migration `20261206235800_revoke_anon_execute_authenticated_rpcs` or the production-applied `20261212143219_account_deletion_receipt_invoker_wrapper`.

The six auth-required functions named by the first migration (`mort_security_self_check`, `open_dispute_v1`, `resolve_dispute_v1`, `submit_evidence_v1`, `submit_review_v1`, and `submit_role_request_v1`) each check caller identity and active-account or staff authorization in their QA definitions. The seventh is `get_account_deletion_receipt_status`, intentionally callable without a session using a 256-bit receipt capability; production moves its `SECURITY DEFINER` implementation behind an unexposed schema and exposes an `INVOKER` wrapper. No data exposure was confirmed from source inspection, but the QA hosted database is behind migration parity and its advisor result needs a forward-migration reconciliation followed by anonymous/authenticated behavior checks.

Production remains at 0 anon-executable `SECURITY DEFINER` functions in the inspected catalog. This QA finding does not authorize or require a production change.

## Individually reviewed functions

| Function | Authorization and mutation review | Result |
| --- | --- | --- |
| `admin_review_team_hustle_v1` | Requires caller identity, active account and admin staff role; blocks self-review; validates decision/reason and poster identity; locks the target row and audits the result. | No authorization defect found in the inspected body. |
| `admin_set_account_status_v2` | Requires admin staff role, non-empty reason, no caller-supplied expiry, a pending role-activation request, and locks the profile/request before delegating to the review RPC. | No authorization defect found in the inspected body. |
| `get_linked_teen_profile_v1` | Requires an eligible guardian relationship and returns a scoped projection (including age band and approximate area, not DOB or contact data). | No authorization defect found in the inspected body. |
| `unlink_guardian` | Revokes only an active link containing the caller; clears the relevant guardian pause and redacts matching safety-ping notifications. | No authorization defect found in the inspected body. |
| `get_my_assignment_payment_status` | Validates provider ID syntax and returns a payment row only when the caller is its payer or payee. | No authorization defect found in the inspected body. |
| `get_my_stripe_payout_status` | Requires an authenticated caller and reads only the caller's connected-account row; returns status fields, not identity or bank details. | No authorization defect found in the inspected body. |
| `list_message_moderation_queue` | Requires active admin/moderator staff role and caps requested results at 100. | No authorization defect found in the inspected body. |
| `submit_safety_report_v2` | Requires auth and request ID; validates categories/context; binds related IDs to one authorized job; serializes retries and rate limits; derives severity server-side. | No authorization defect found in the inspected body. |
| `create_support_ticket` → `create_support_conversation` | The wrapper itself has no caller check, but the delegated definer RPC checks the caller is active, validates source/category/body, binds related subjects to caller access, rate-limits, and scopes the ticket to `auth.uid()`. | No authorization bypass found. The compatibility wrapper supplies a random request UUID, so client retries through this legacy signature are not idempotent; no shipping client reference was found in the repository search. |
| `get_runtime_feature_status` | Read-only status projection over the primary release and Stripe-control rows; returns a fail-closed object if controls are absent. | No mutation or caller-controlled row access found. It still reports the legacy `real_document_collection` bit directly; the separate effective-intake RPC and database/storage gates must remain authoritative. |

## RLS and direct-write checks sampled

- The production `jobs` table has `jobs_require_protected_mutation`, a `BEFORE INSERT OR DELETE OR UPDATE` trigger that rejects direct writes when `current_user` is `anon` or `authenticated`. This trigger is part of the protection around the owner update policy, which otherwise permits an `approved` safety-review field in its check expression.
- The direct `job_applications` INSERT policy is not sufficient by itself to create an application. Migration `20261031235500_restrict_direct_job_application_inserts.sql` revokes `INSERT` from `authenticated`; applications must go through the eligibility RPC. Hosted tests should continue verifying the grant as well as RLS.
- Sampled profile policies restrict profile reads to self/staff and self-updates to the caller. Storage object policies inspected were authenticated and folder/relationship scoped for avatars, proof uploads, chat attachments, support evidence, and verification evidence. Verification evidence additionally has a restrictive intake policy requiring the effective approval gate.
- The 21 no-policy advisor entries are not considered exposed solely because RLS is enabled. A table-by-table effective-privilege review and API role tests remain necessary.

## Hosted Edge Function and Stripe snapshot

Read-only Supabase management inventory on 2026-12-14 returned 31 active production Edge Functions and 21 active QA Edge Functions. The new job-funding/Connect/refund/transfer functions are present only in QA; production currently exposes the legacy assignment PaymentIntent/webhook/runtime endpoints. This is consistent with the production release boundary and is not evidence that the QA provider lifecycle passed.

The QA Stripe runtime row reports `mode=sandbox`; `payments_enabled`, `job_funding_enabled`, `transfers_enabled`, `refunds_enabled`, `payouts_approved`, and `connected_onboarding_enabled` are all false. The production row reports `mode=disabled` with the same controls false. No Stripe account, charge, transfer, refund, payout, webhook, or runtime setting was changed.

The latest exact-head CI run available at review time skipped `stripe-provider-e2e`, `stripe-connect-preflight`, and `stripe-hosted-regression`. The deployment inventory reports function presence/version only; it does not validate provider signatures, idempotency, source parity, or end-to-end payment behavior. QA test credentials and signed webhook delivery remain external requirements; production deployments remain gated on the reviewed model and owner approvals.

## Open verification

1. Review the remaining live `SECURITY DEFINER` functions individually, including every overload and the private helpers they call; capture function hashes so later definition changes invalidate the review.
2. Execute authenticated and anonymous REST/RPC attempts against the isolated QA project for Teen, Adult, Guardian, Admin, Moderator, and unrelated accounts. Confirm job direct writes and application direct INSERT fail while authorized RPC paths succeed.
3. Verify Storage policy behavior with owned, related, unrelated, and staff accounts; catalog predicates alone do not prove object-level behavior.
4. Enable Supabase Auth leaked-password protection only through the owner-approved hosted configuration process, then run signup, password-change, and recovery regressions.
5. Keep the legacy runtime status bit from enabling evidence intake; verify the effective readiness RPC, trigger, and restrictive Storage policy together.

The latest production read-only findings do not authorize production changes. PR #149 and its exact-head CI remain the integration path for source changes.

## Fresh migration and RPC parity recheck — 2026-12-14

The read-only migration ledgers were rechecked after the latest PR #149 CI run. Production has 158 recorded migrations and ends at `20261212201124_support_chatbot_port`. QA has 232 recorded migrations and ends at `20261209120548_fix_message_moderation_log_rowcount_bug`. The differing ledger sizes are not a parity score: QA includes differently timestamped/reconciled entries, so compare migration names and live definitions.

Production's post-QA migration tail includes the anonymous-execute revokes, deletion receipt INVOKER wrapper, staff self-review and authoritative alert checks, verification-evidence eligibility, safety-report binding, current-staff-roles RPC, support ports, structured guardian invite response, password-attestation service reader, and verified-status execution gate. These need an owner-coordinated QA reconciliation and role/advisor retest; no migrations were applied during this recheck.

The current exact-head `MORT CI` run `49228591324` passes `production-replica-acceptance`, `backup-restore-drill`, `disaster-recovery-drill`, `stripe-contracts`, and `stripe-security-freeze`. Its `stripe-local-regression` fails later in `qa-complete-multi-user-isolation.mjs` at the guardian invite acceptance assertion after the marketplace job/application steps pass. Direct read-only inspection of the hosted definitions isolates the contract mismatch:

- Production `public.accept_guardian_invite(text)` returns `jsonb` with `{ok: true, link_id: ...}` on success, matching the shipping client contract and production-baseline migration `20261212150755_accept_guardian_invite_structured_response.sql`.
- QA's same RPC returns a bare `uuid`. Its invite creation RPC returns the invite object, but acceptance therefore cannot satisfy the current test's structured-response assertion.
- The generic source migration `20261101004500_require_active_guardian_for_teen_access.sql` returns structured `jsonb` and preserves the rate-limit rejection counter by returning expected failures normally. The hosted QA definition is not at that source contract despite the similarly named earlier ledger entry.

This is confirmed QA schema/source drift, not evidence that guardian linking has passed or that an authorization defect exists. The required integration dependency is to reconcile the guardian-acceptance RPC to the reviewed generic contract (or the production-baseline response contract with equivalent eligibility, email confirmation, invite binding, replay, and rate-limit protections), then rerun the isolation workflow. Keep the regression assertion strict. The hosted QA project was not mutated during diagnosis; no production change is authorized by this evidence.
