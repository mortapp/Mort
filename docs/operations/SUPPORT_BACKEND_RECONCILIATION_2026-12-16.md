# Support backend reconciliation — 2026-12-16

## Read-only hosted status

A read-only catalog check on production project `jxbnrkasktbhtiujkhay` supersedes the older 2026-12-07 finding that the canonical support schema was absent. Production currently has the support conversation, message, ticket, evidence, knowledge-base, rate-limit, retention, and staff-assignment tables. `public.support_internal_authorize()` exists as an invoker function with an empty search path and `EXECUTE` restricted to `service_role`. The support Edge Functions are listed as `ACTIVE` in the project.

The catalog check does **not** prove the deployed chatbot handoff works end to end, that the deployed function source matches this branch, that `SUPPORT_SCHEMA_READY` is configured correctly, or that a human staffed queue receives and closes cases. No support requests or tickets were created in production.

The isolated QA project `ckcxakhxqlkhppsxxjhv` (`mort-p-backend-test`) is incomplete for full chatbot testing: it has only the support ticket/evidence subset (including `support_tickets`, `support_ticket_messages`, evidence attachments/access audit, and internal authorization) and lacks `support_conversations`, `support_messages`, KB, and the rest of the chatbot schema. Its support function catalog has only `support_internal_authorize()`. Do not claim full hosted chatbot or human-handoff QA from this project.

## Remaining support acceptance

1. Provision a dedicated isolated QA project with the complete production-compatible support migration chain and deployed function versions; do not repurpose production.
2. Run the existing end-to-end suite for teen, adult, guardian, suspended user, support agent, and support manager, including privacy redaction, deterministic responses, replay/idempotency, urgent safety handoff, ticket claim/reply, evidence upload/download, retention, and non-staff denial.
3. Verify a real synthetic handoff reaches the staffed support queue and receives a human response. Keep urgent safety escalation available even under ordinary rate limiting.
4. Reconcile production function versions and configuration against a reviewed commit through read-only deployment evidence, then obtain operations sign-off before changing any production function or secret.

Production deployment and secret changes were not performed during this review.
