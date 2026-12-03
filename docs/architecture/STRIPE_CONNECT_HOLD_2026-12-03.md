# Stripe Connect architecture — HOLD (3 December 2026)

Status: **not activated**. Production payment, Connect onboarding, funding, transfers, refunds, payouts, live mode, and payout approval remain `false`.

This document records the intended sandbox architecture. It is not Stripe approval, legal approval, or a production rollout.

## Business model

MORT is a marketplace intermediary for small local gigs. It is not an employer, payroll system, or staffing agency. Adults and businesses fund gigs. Eligible teens may be recipients only under a structure Stripe and counsel approve in writing.

## Funds flow (sandbox only, until written approval)

1. An adult or business customer pays MORT's platform for a specific gig. The server sets amount and currency. The client never supplies the authoritative amount, destination, or fee.
2. Stripe webhooks are the only source of payment state. Signatures are verified with the environment's webhook secret. Processing is idempotent for duplicate, delayed, and out-of-order events.
3. A transfer or payout to a recipient happens only after:
   - the gig is in a server-confirmed completed state;
   - the connected account is the approved destination for that gig;
   - recipient eligibility (age, guardian/account-owner rules, capabilities) passes server-side;
   - runtime controls for transfers and payout approval are explicitly enabled.
4. Refunds, disputes, reversals, and payout failures update the same ledger. A client return from Checkout does not mark a payment successful.

## Under-18 recipients

Do not create a teen connected account or enable payouts until Stripe confirms, in writing, for the launch country:

- the Connect account type;
- who the legal account owner must be (teen, guardian, or neither);
- whether Guardian Mode may stay optional for ordinary non-paid use;
- KYC, tax, bank, refund, dispute, and negative-balance duties.

Platform `charges_enabled` or `payouts_enabled` is not teen-recipient approval.

## Current code boundary

- Production still runs the older assignment payment-intent, assignment webhook, and runtime-status functions.
- Connect onboarding, marketplace webhook recovery, and adult funding UI remain in open draft PRs ([#131](https://github.com/mortapp/Mort/pull/131), website [#38](https://github.com/mortapp/mort-web/pull/38)).
- Hosted provider tests stay blocked on QA-only secrets ([issue #56](https://github.com/mortapp/Mort/issues/56)).
- Live mode stays off. No production Stripe secret, webhook, or control is changed by this document.

## Exit criteria before any live control flips

1. Exact-head CI for the Connect webhook code passes, including local regression.
2. QA uses QA-only secrets with no production fallback.
3. A genuine signed Connect `account.updated` or payout event is observed in sandbox.
4. Funding, duplicate and delayed webhooks, refunds, disputes, transfers, reversals, payout failure, and reconciliation pass in sandbox.
5. Written Stripe decision and legal approval for the under-18 arrangement are stored.
6. The release owner separately authorizes the production schema, function, and secret rollout.
