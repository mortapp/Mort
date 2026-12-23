# Support backend reconciliation required — 2026-12-03

## Live production finding

Read-only inspection of project `jxbnrkasktbhtiujkhay` found no public/private base tables whose names contain `support`. In particular, the following required tables are absent:

- `support_conversations`
- `support_messages`
- `support_tickets`
- `support_ticket_messages`
- `support_user_preferences`
- `support_kb_documents`

The production function catalog also has no `public.support_internal_authorize()` RPC.

The support Edge Function runtime expects this canonical backend. Without it, user requests cannot create/read conversations or open human handoff tickets, and internal operations cannot pass the service-role authorization probe.

## Canonical source exists; do not replace it with a parallel schema

The repository already has a mature support implementation in the historical migration chain, including:

- `support_tickets`, `support_ticket_messages`, assignments, ticket audit events, evidence attachments, and evidence access events
- `support_conversations`, `support_messages`, ticket events, KB documents/chunks, AI feedback/incidents/evaluations, action audit, rate limits, escalation rules, macros, retention jobs, and user preferences
- human operations including staff claim/assignment/release, internal notes, appeals, staff reply/status changes, backlog aging, and operations dashboard
- caller-bound RPCs, active support-role helpers, owner/staff RLS, guarded Storage access, and Edge Function routes for chatbot, triage, KB, ticket creation, escalation, attachments, feedback, and retention

The canonical support schema is not a new minimal ticket pair. Do not create a competing `support_tickets`/`support_ticket_messages` model with a different set of columns/statuses, and do not enable the website's old form against an invented schema.

## Deployment drift and fail-closed protection

The **integration source** now includes a server-only `SUPPORT_SCHEMA_READY` gate. It defaults closed unless explicitly set to `true`, and returns a controlled `503 support_temporarily_unavailable` response with the public support email. It is covered by Deno tests.

However, read-only inspection of the **currently deployed production Edge Function source** shows that this gate is not deployed yet. The deployed shared runtime for `support-create-ticket`, `support-chat`, `support-escalate`, `support-admin-copilot`, `support-upload-authorize`, and `support-retention-cleanup` contains no `SUPPORT_SCHEMA_READY` check and still attempts its old support RPC workflow. It also calls `public.support_internal_authorize()`, which is absent from the live database. Therefore do not describe the deployed support endpoints as fail-closed or operational. Treat them as unavailable until the canonical schema is restored and a reviewed Edge Function deployment adds the guard.

The pending baseline source `20261122154000_support_internal_auth_probe.sql` only adds a narrow service-role admission probe; it does not create the missing support tables, restore RPCs, or fix deployed Edge Function drift.

## Required recovery sequence

1. Recover the complete canonical support migration history from protected Git history or backup. Preserve original file contents and migration ordering.
2. Reconcile all dependencies against the current production architecture, including current `profiles`, jobs/applications, disputes, role types, account-deletion state, and service-role authorization. Do not assume the July schema is drop-in compatible with the October/December production schema.
3. Build a reviewed, additive port of the canonical support model into an isolated production-shaped Supabase branch. Preserve existing MORT support contracts and avoid duplicate tables.
4. Restore ticket ownership and participant RLS, moderator/staff assignments, internal-note privacy, audit/access events, evidence upload/download authorization, rate limits, KB publication review, retention, and human escalation.
5. Validate the chatbot deterministic safety classifier and disabled-provider mode before any external provider is considered.
6. Test cross-user ticket reads, guardian non-access to teen conversations, staff authorization, attachment rejection, ticket idempotency, and account-deletion interactions.
7. Apply the reviewed migration set using the standard production release process; verify catalog fingerprints and all RPC grants.
8. Only then set the protected Edge Function secret `SUPPORT_SCHEMA_READY=true` and redeploy the affected support Edge Functions. Run synthetic smoke tests and verify a user can obtain a human-support fallback.

## Website production drift

Read-only inspection of the website repository's deployed `main` source also found:

- `app/app/support/page.tsx` queries `public.support_tickets` for the requester history.
- `app/app/admin/page.tsx` queries `public.support_tickets` for the admin queue.

Both queries target tables absent from the live production database. They therefore fail against the current production schema. Website integration PR #48 removes these unsupported queries and displays the `support@mortapp.org` / Safety Center fallback, but that branch has not been merged or deployed. Do not commit the fallback directly to `main` while the production release freeze remains in force.

## Current product behavior

The website integration PR was changed to show `support@mortapp.org` and Safety Center guidance, with no support-table queries or mutations. The unsafe parallel ticket migration was removed from the consolidated mobile PR and is no longer queued for production approval.

No production support schema, Edge Function, secret, ticket, or user data was changed by this remediation. The current deployed Edge Functions remain on their prior source and are not protected by the new repository guard.


## Source-recovery update — 2026-12-07

The canonical support migration sources have now been located in the repository's historical migration chain, including the original ticket foundation, staff queue, evidence/payment extensions, chatbot foundation, provider budget, human-operations layer, and later AI hardening. This supersedes the earlier statement that the source history still needs to be recovered from Git.

That recovery does **not** make those migrations safe to replay against the current production project. They were authored against the older MORT schema and older project generation; the current production project uses the October–December schema, different role/status types, current profile and job contracts, and newer authorization helpers. Several legacy migrations also extend pre-existing support tables rather than defining a complete standalone schema.

The required next step remains an additive, reviewed compatibility port of the complete canonical support model into an isolated production-shaped Supabase branch. Preserve the existing contracts and privacy controls: ticket ownership, participant RLS, staff assignment and expiry, internal-note separation, audit/access events, evidence authorization and retention, idempotency, rate limits, knowledge-base publication review, and human escalation. Do not replay the July migration chain blindly and do not create a competing minimal ticket schema.

Live production recheck on 2026-12-07 confirms:

- No public support ticket, support message, or support conversation tables exist.
- `public.support_internal_authorize()` exists and is service-role-only, but that probe does not provision the support schema or RPCs.
- The integration Edge Function runtime checks `SUPPORT_SCHEMA_READY` before body parsing and authorization. This is source-only; the deployed production functions have not been updated with the guard.
- The website integration PR uses an email/Safety Center fallback and removes support-table reads; the website PR remains unmerged.

Support must remain unavailable until the compatibility port is tested, the schema and RPCs are deployed through the reviewed release process, and guarded Edge Functions pass hosted smoke tests. No production mutation was performed as part of this update.
