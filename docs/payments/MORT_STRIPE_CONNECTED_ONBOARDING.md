# Stripe Connected Onboarding

> **Superseded for new account creation as of 2026-12-04:** do not provision a teen-owned connected account. The current endpoint is a sandbox-only legacy/QA implementation and is not approved for real teen or guardian onboarding. The implementation target is a guardian-owned connected account plus a separate, payment-specific teen-to-guardian authorization/mapping. See [MORT Stripe guardian-owned Connect decision](MORT_STRIPE_GUARDIAN_OWNED_CONNECT_DECISION_2026-12-04.md).

The user starts payout setup from the earnings screen. The server validates the Supabase session, rate limit, role, environment, and runtime gates before creating a connected account or one-time Stripe-hosted Account Link. URLs must use approved HTTPS origins; expired links are regenerated server-side.

MORT displays only synchronized capability state: setup required, in progress, action required, restricted, or ready. A browser return is not proof of completion. Provider webhook/account state must establish requirements and capability status, and the server rechecks transfer eligibility at money movement time. MORT does not collect bank account or identity fields itself.

The previous Accounts v2 candidate provisioned recipient-only Express accounts for synthetic teen QA profiles. That design is superseded as the target architecture by the guardian-owned model. Do not use this endpoint for a real teen or guardian; do not treat an ordinary MORT Guardian Mode link as payment authorization. The endpoint and its schema must be redesigned before any new QA onboarding under the guardian-owned model. Use the [sandbox connector runbook](MORT_STRIPE_SANDBOX_CONNECT_WEBHOOK.md) only for the existing isolated QA implementation.
