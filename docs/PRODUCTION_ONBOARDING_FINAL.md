# Production Onboarding Contract

Status: Stage 1 implementation candidate. The client and forward-only migration are implemented; production activation is blocked by the conditions in `KNOWN_ISSUES.md`.

The production Flutter client has exactly four primary onboarding screens:

1. `account` — DOB, role, display name, username, privacy-safe general area, and supported adult account metadata.
2. `work_preferences` — teen categories, availability, and transportation; adults and guardians receive no invented required fields.
3. `safety_support` — safety essentials, **required Guardian Mode enrollment for teen accounts**, and notification intent. A teen cannot skip guardian setup and still complete onboarding or gain marketplace access. Native notification permission remains device truth.
4. `review` — one Review & finish screen with current versioned legal requirements and one Finish action.

`complete` is a terminal server state, never a fifth user-facing step. Flutter renders `get_my_onboarding_progress_v2()` and reconciles after every save. Local fields are drafts only.

Completion is derived from canonical server data. `complete_my_onboarding_v2()` must lock the caller's profile and rerun account, role-specific work, safety-support, active eligible guardian-link/consent, and current legal-version checks before completion. Direct authenticated `UPDATE`/`UPSERT` remains denied.

A teen whose guardian link is missing, skipped, revoked, expired, or ineligible must remain restricted to guardian setup and permitted account/support flows. The same gate must be enforced in server RPCs, RLS-sensitive operations, Edge Functions, Flutter, and web; client-side route guards alone are insufficient.

Request identity remains scoped by authenticated user, operation, step, request UUID, payload version, and canonical payload hash. Same-payload replay returns the stored result; changed payload under the same request identity is rejected; cross-user IDs are independent; advisory transaction locks serialize concurrent retries and Finish calls.

The Expo project is reference-only. Its onboarding route no longer writes completion, and the Expo production build profile fails closed. Flutter is the sole supported production client.

Job payment and digital MORT purchases remain distinct. Onboarding contains no paywall.
