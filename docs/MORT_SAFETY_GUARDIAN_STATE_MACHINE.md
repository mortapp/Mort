# MORT Safety And Guardian State Machine

Updated: 2026-12-03

## Operating Boundary

MORT provides software safety workflows. It does not monitor continuously, dispatch emergency services, guarantee a human response, or physically intervene. Emergency guidance is loaded from hosted jurisdiction configuration; the current US/Indiana configuration directs immediate danger to 911.

## Guardian Mode — Required for Teen Marketplace Access

Guardian Mode is mandatory for every teen account using MORT. A teen must have an active, eligible, mutually accepted guardian connection before marketplace access is granted.

Connection lifecycle: `not_started -> invited -> active -> revoked/expired/ineligible`. Only `active` with both parties' current consent and eligibility satisfies the gate. Skipping, declining, expiring, unlinking, or revoking a link leaves the teen in a restricted guardian-setup state; it must not permit marketplace access.

The required gate is server-authoritative and must cover browsing, applications, marketplace messaging, acceptance, job start/completion, and payout-related actions. Client navigation is supplementary, never the enforcement boundary.

An active link grants only least-privilege, purpose-limited guardian visibility. It does not expose private job chat, private Support conversations, report evidence, exact location, identity documents, payout credentials, or administrative data. Guardian status never grants staff/admin privileges.

**Per-job approval is separate.** Required Guardian Mode enrollment does not automatically require a guardian to approve every gig. Job-specific approval remains a separate policy predicate when required by the job risk classification, jurisdiction, or law.

At age-out, guardian visibility stops according to the reviewed age-transition policy. The account must transition to the applicable adult flow without relying on a stale guardian link.

## Implementation status

The existing optional-guardian implementation and QA assumptions are incompatible with this policy. Required-link enforcement has not yet been certified across Supabase, Flutter, web, and legacy clients. Do not treat the policy change as implemented until the server-side gates and regression suite pass.

## Safety Actions and Evidence

Existing report, block, Safety Ping, active-job check-in, incident, evidence-preservation, and staff-alert boundaries remain unchanged. Guardian notifications must remain redacted, authorized, and audited.
