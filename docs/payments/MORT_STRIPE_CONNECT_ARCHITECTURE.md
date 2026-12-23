# Stripe Connect Architecture

> **Architecture update (2026-12-04):** the existing user-keyed connected-account mapping and teen-recipient account proposal are not the target for new onboarding. The implementation target is a legally guardian-owned connected account, with a distinct payment-specific authorization and teen-to-guardian mapping. See [MORT Stripe guardian-owned Connect decision](MORT_STRIPE_GUARDIAN_OWNED_CONNECT_DECISION_2026-12-04.md). Do not create new teen-owned connected accounts or enable live money movement based on this legacy design.

Environment-specific provider IDs are stored in `private` tables with forced RLS. The existing table remains keyed by `user_id`, now explicitly representing the legal guardian account owner. PR-only migration `20261205133200_stripe_guardian_owned_connect_v1.sql` adds a separate payment-specific guardian authorization and teen-to-guardian recipient mapping. Until that migration is reviewed, replayed on an isolated database, and deployed through the approved release process, production remains on the prior schema and no guardian-owned onboarding is available. Account creation and Account Link generation occur in authenticated Edge Functions; return and refresh origins must match a server allowlist.

Job funding is implemented around separate charges and transfers:

1. An accepted immutable contract version creates a payment obligation.
2. The server derives base pay and the owner-approved flat service fee per completed gig, then binds total, currency, transfer group, policy version, and idempotency key. Percentage-based pricing is not permitted; the current test policy remains zero until pricing approval.
3. The adult presents Stripe PaymentSheet. The current PaymentIntent uses default automatic capture; it is not a delayed authorization hold.
4. A correctly signed webhook marks funding state.
5. Completion, cancellation, refund, and dispute gates determine whether settlement may proceed.
6. The server creates at most one transfer to the eligible connected account.
7. Webhooks and reconciliation synchronize transfer, payout, refund, and dispute state.

Because separate charges and transfers place the platform in the fund-flow path, the legal entity, account type, connected-account legal owner, guardian/minor eligibility, provider fee payer, refunds, disputes, negative balances, and payout responsibility require written provider and qualified legal/finance approval. A functional API or hosted onboarding link is not that approval. Platform-balance holding is not escrow; do not promise escrow treatment or hold proceeds pending task completion without explicit Stripe confirmation and qualified legal review.

Live mode requires all runtime flags plus dated owner approval. Sandbox and live records cannot share provider references. Test and production projects, secrets, and webhook endpoints remain separate. No production deployment or live financial activity is authorized by this document.
