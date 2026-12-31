# STRIPE_PRODUCTION_CHECKLIST.md

**Date:** 2026-12-23  
**Verdict:** **NO-GO** for production payment launch.

## Deployment checklist (source only; do not apply without separate approval)

- [ ] Independent review of additive production-baseline migrations `20261223170000` … `20261223174000`
- [ ] Replay those migrations on a production-faithful replica and re-run the 42+11 SQL suites
- [ ] Deploy Edge Functions: `stripe-webhook`, `stripe-create-transfer-reversal`, `stripe-reconcile-ledger`, existing funding/Connect functions
- [ ] Configure test-mode secrets, including optional restricted keys `rk_test_`, without printing values
- [ ] Register platform snapshot webhooks and Connect events, including `charge.dispute.funds_withdrawn`, `charge.dispute.funds_reinstated`, and `account.application.deauthorized`
- [ ] Register the Accounts v2 thin event destination
- [ ] Schedule `stripe-reconcile-ledger` with the operations secret
- [ ] Confirm all nine production Stripe runtime controls remain false and mode remains `disabled` until a separate release
- [ ] Confirm live onboarding stays gated by `stripe_live_mode_enabled` and `live_owner_approved`
- [ ] Complete hosted sandbox E2E with synthetic QA users only
- [ ] Obtain Stripe written configuration confirmation and legal review listed in `STRIPE_COMPLIANCE_BLOCKERS.md`

## Rollback plan

1. Leave production unapplied until approval. Source rollback is `git revert` of this branch.
2. If a reviewed apply later occurs and must be reversed: disable Stripe runtime controls first (`mode=disabled`, all money-movement flags false).
3. Do **not** drop newly added private tables in an emergency; revoke service-role execute on the new RPCs and keep historical ledger rows.
4. Restore previous webhook allowlists by redeploying the prior `stripe-webhook` revision.
5. Re-enable only after reconciliation shows matched PaymentIntents, transfers, reversals, refunds, disputes, and payouts.

## Monitoring / alerting checks

- Webhook claim failures, lease expiry, and replay payload mismatches
- Reconciliation runs in `private.stripe_reconciliation_runs` with `needs_review` / `failed`
- Open `private.stripe_negative_balance_reviews` and `negative_balance` financial incidents
- Age-18 transitions in `adult_account_required`
- Deauthorized connected accounts with `onboarding_status=disconnected`
- Transfer reversals stuck in `pending` or `needs_review`
- Restricted/disabled connected-account transfer attempts

## Final acceptance report

Local engineering evidence on this branch:

- Deno: 115 passed, 0 failed
- Guardian contract Node tests: 17 passed, 0 failed, 0 skipped
- Local production-shaped SQL: 53 passed, 0 failed
- Hosted sandbox E2E: not run
- Production: untouched

## Readiness ratings

| Area | Rating | Reason |
| --- | --- | --- |
| Engineering | Conditional / not launch-ready | Core gaps in this directive are implemented and locally verified; replica Docker acceptance and hosted E2E remain open. |
| Legal | Not ready | Consent copy, minor contracting, age-18 transition, and tax/payout duties need counsel. |
| Payment | Not ready | Live mode off; Stripe configuration confirmation outstanding; no hosted money-movement proof. |
| Operational | Not ready | Reconciliation schedule, negative-balance review staffing, and webhook destination are not in production. |
| Overall launch | **NO-GO** | External approvals and hosted verification are incomplete. |

## Production go / no-go

**NO-GO.**

This branch is a production-completion engineering increment on top of PR #149. It is not authorization to apply migrations to production, deploy payment functions, enable live Stripe, or move real money.
