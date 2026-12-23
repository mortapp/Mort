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
