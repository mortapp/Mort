# Migrations blocked from production — 2026-12-12

| Migration | Chain | Status | Reason |
| --- | --- | --- | --- |
| `20261205133200_stripe_guardian_owned_connect_v1.sql` | `supabase/migrations` (generic/Stripe chain) | Blocked; removed from `PENDING_PRODUCTION_APPROVAL.txt` | Depends on Stripe objects that only exist in the generic chain (for example `private.stripe_payment_resolutions`, created by `20260722202208_mort_0_9_3_payment_resolution.sql`). Production has only the minimal assignment PaymentIntent schema, so the replica replay fails with `relation "private.stripe_payment_resolutions" does not exist` (CI run 48987847732, job `production-replica-acceptance`). |

## What this means

- Guardian-owned Connect is implemented and tested on the generic chain and on the hosted test project `mort-p-backend-test` (`ckcxakhxqlkhppsxxjhv`). It is not deployable to production until the production Stripe payment schema is ported additively and reviewed.
- Stripe runtime controls on production remain off. Nothing here changes live payment behavior.
- The production replica and disaster-recovery drill replay `APPLIED_PRODUCTION_MIGRATIONS.txt` plus `PENDING_PRODUCTION_APPROVAL.txt`; keeping this file out of the pending list restores those drills to production-faithful inputs.

## Required before production

1. Port the production Stripe payment schema (payment resolutions, refunds, disputes, payout records) as a production-baseline migration, additively.
2. Re-run the guardian Connect adversarial suite against the replica built from that port.
3. Separate approval to enable any Stripe runtime control.

## 2026-12-23 additive port

The following source-only production-baseline migrations now exist for isolated replay. They are **not** applied to production:

- `20261223170000_stripe_marketplace_schema_port_v1.sql`
- `20261223170500_stripe_webhook_observation_v3_port.sql`
- `20261223171000_stripe_guardian_owned_connect_v1.sql`
- `20261223174000_stripe_reversals_disputes_reconciliation_age18.sql`

They remain listed in `PENDING_PRODUCTION_APPROVAL.txt`. Live Stripe flags stay false until a separate reviewed release.
