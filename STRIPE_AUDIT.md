# STRIPE_AUDIT.md

**Date:** 2026-12-23  
**Branch:** `cursor/stripe-connect-payment-completion-7b94`  
**Base:** `ops/production-readiness-2026-12-12` (PR #149, `2e536db2789abd775a5d6dff9b7c40c69c448425`)  
**Production mutated:** no  
**Live Stripe mode / real money:** not used

## Cross-PR dependency snapshot

| PR | Branch | Payment / migration relevance |
| --- | --- | --- |
| [#148](https://github.com/mortapp/Mort/pull/148) | `integration/mort-single-master-pr-2026-12-03` | Original guardian-owned Connect design, Accounts v2 sandbox provisioning, webhook observation work. Draft. |
| [#149](https://github.com/mortapp/Mort/pull/149) | `ops/production-readiness-2026-12-12` | Current start point. Guardian Connect adversarial 42/42 on the hosted test project. Guardian migration blocked from production replica because `private.stripe_payment_resolutions` was absent. Hosted Stripe jobs skipped without `QA_*` secrets. |
| [#150](https://github.com/mortapp/Mort/pull/150) | `cursor/security-teen-safety-audit-782c` | Security/teen-safety fixes on `main`. Not merged into this branch. Payment work here does not overwrite those files. |
| [#151](https://github.com/mortapp/Mort/pull/151) | `cursor/flutter-mobile-production-quality-6c03` | Flutter production-flow repairs on `main`. Payment history remains a documented mobile blocker. Not merged here. |
| [#152](https://github.com/mortapp/Mort/pull/152) | `cursor/backend-stabilize-e0ba` | Generic migration-chain repair and backend authorization on `main`. Relocated three December production-only migrations out of `supabase/migrations`. This Stripe branch stays on the PR #149 chain and does not rewrite #152. |

## Schema drift

Production baseline (`jxbnrkasktbhtiujkhay` recovery dump, 2026-11-12) currently has only:

- `private.stripe_connected_accounts`
- `private.stripe_customers`
- `private.stripe_payment_intents` (assignment PaymentIntent ledger)
- `private.stripe_runtime_controls` (production column names: `payments_enabled`, `connected_onboarding_enabled`, …)
- `private.stripe_webhook_events`

The generic/Stripe chain additionally has marketplace tables (`stripe_job_payment_intents`, refunds, disputes, payouts, resolutions, settlements, tips, reconciliation leases) and guardian-owned Connect tables.

`BLOCKED_FROM_PRODUCTION_2026-12-12.md` recorded that `20261205133200_stripe_guardian_owned_connect_v1.sql` cannot replay on the production replica until those prerequisite objects exist.

This branch adds an **additive** production-baseline port:

1. `20261223170000_stripe_marketplace_schema_port_v1.sql`
2. `20261223170500_stripe_webhook_observation_v3_port.sql`
3. `20261223171000_stripe_guardian_owned_connect_v1.sql` (copy of the generic guardian migration)
4. `20261223174000_stripe_reversals_disputes_reconciliation_age18.sql`

These files are listed in `PENDING_PRODUCTION_APPROVAL.txt`. They were **not** applied to production.

Local isolated PostgreSQL replay of that port plus the original 42 guardian adversarial cases, 11 completion cases, and webhook replay checks: **53 pass, 0 fail**.

## Existing verified payment controls preserved

- Guardian-owned Accounts v2 sandbox provisioning (`stripe_sandbox_connect.ts`)
- Live Connect onboarding remains gated (`requireSandboxConnect`, live flags false)
- Webhook signature verification, dual platform/Connect secrets, v2 thin-event allowlist
- Lease-based webhook claim/finish (`stripe_server_claim_webhook_event_v3`)
- Payment-specific guardian consent separate from optional Guardian Mode
- Teen initiation, guardian acceptance, revocation, and fail-closed legacy teen-owned prepare

## Gaps closed in this pass

| Gap | Previous state | This branch |
| --- | --- | --- |
| Production-baseline schema parity | Guardian migration blocked | Additive port + local replay |
| Transfer reversals | `transfer.reversed` observed; no `createReversal` | Idempotent prepare/record RPCs + `stripe-create-transfer-reversal` |
| Dispute fund movement webhooks | `created/updated/closed` only | `funds_withdrawn` / `funds_reinstated` |
| Connect deauthorization | `account.updated` / `account.deleted` | `account.application.deauthorized` disconnects and freezes mappings |
| Negative connected-account balance | Silent/unhandled | Unrecovered cents + `stripe_negative_balance_reviews` + financial incident |
| Scheduled reconciliation | Table/RPC foundation; no ledger worker | `stripe-reconcile-ledger` + snapshot/stuck-lease RPCs |
| Restricted keys | `sk_test_` / `sk_live_` only | Also `rk_test_` / `rk_live_` with mode checks |
| API version | Ephemeral keys pinned; server clients unpinned | Shared `STRIPE_API_VERSION = 2026-11-18.endive` |
| Age-18 transition | Resolver already required teen age 13–17 | Explicit freeze RPC, mapping `review_required`, adult-account transition record |

## Stripe test / sandbox findings

- Deno unit tests ran locally in test-mode stubs only. No Stripe secret values were printed.
- Hosted sandbox E2E was **not** run. PR #149 CI already recorded hosted Stripe jobs as skipped because `QA_*` secrets are missing. Skipped is not a pass.
- v2 thin event destination remains an external configuration prerequisite.

## Remaining technical / external gaps

See `STRIPE_COMPLIANCE_BLOCKERS.md`. Engineering work in this branch does not constitute Stripe underwriting, legal approval, or production enablement.
