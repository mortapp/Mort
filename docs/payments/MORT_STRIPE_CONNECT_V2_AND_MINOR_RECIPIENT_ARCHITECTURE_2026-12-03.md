> **Superseded as the MORT account-ownership target on 2026-12-04.** This earlier proposal's teen-owned recipient configuration is not the implementation target following Stripe support's written guardian-ownership guidance. Do not use it to provision new teen accounts. The new decision is [MORT Stripe guardian-owned Connect decision](MORT_STRIPE_GUARDIAN_OWNED_CONNECT_DECISION_2026-12-04.md). Retain this document only as historical design context; any Accounts v2 recipient configuration must be revalidated against the guardian-owner model and confirmed by Stripe.

# MORT Stripe Connect v2 and minor-recipient architecture

**Status: architecture decision required; no Stripe onboarding or financial controls are enabled.**  
**Target:** United States launch, marketplace model, teen users ages 13–17.  
**Production project:** `jxbnrkasktbhtiujkhay`.

This is a proposed implementation boundary, not legal advice, Stripe approval, escrow approval, or permission to activate payments.

## 1. Verified current state

A read-only production inspection on 2026-12-03 found:

- `private.stripe_connected_accounts`: 0 rows (0 test, 0 live).
- `private.stripe_payment_intents`: 0 rows (0 test, 0 live).
- `private.stripe_webhook_events`: 0 rows.
- All Stripe production controls remain disabled: payments, connected onboarding, job funding, transfers, refunds, live mode, live owner approval, connected-account approval, and payout approval.
- Production code's connected-account creator currently calls Accounts v1 `stripe.accounts.create({ type: "express", capabilities: { transfers: { requested: true } } })`; onboarding uses `stripe.accountLinks.create(... type: "account_onboarding")`; status uses v1 `details_submitted`, `charges_enabled`, `payouts_enabled`, and `capabilities.transfers`.

Because no connected accounts or financial records exist, MORT should migrate its recipient-account design before any real teen or guardian is onboarded. Do not create parallel v1 and v2 accounts for the same user.

## 2. Recommended marketplace funds flow

MORT is a two-sided marketplace: an adult/business funds a one-off task, an eligible teen completes it, and MORT coordinates the marketplace transaction. The platform—not a client app—must remain authoritative for payment state, recipient, fee, transfer timing, refund, dispute, and reversal.

Use **separate charges and transfers** for the intended hold-until-task-completion model:

1. An adult poster creates a funding request for a server-priced task. The server revalidates the task, amount, currency, poster identity, and task eligibility.
2. MORT creates a platform PaymentIntent/Checkout payment with an immutable task/transfer-group reference. The client-supplied amount or destination is never authoritative.
3. Only verified Stripe webhooks update payment state. A browser/app success redirect is display-only and never proof of payment.
4. Keep the proceeds on the platform Stripe balance until the task is in an allowed terminal completion state, the dispute/claim window has been evaluated, and the approved recipient has an active transfer capability.
5. Calculate the recipient amount on the server from the gross paid amount less the approved MORT fee and any permitted adjustments. For separate charges and transfers, do not use `application_fee_amount`; transfer the net amount and retain the difference as the platform fee.
6. Create the transfer server-side with an idempotency key, the matching transfer group, and `source_transaction` when appropriate to ensure the transfer is tied to the charge and waits for funds availability.
7. Persist transfer IDs, amounts, fee breakdown, balance transaction IDs, webhook event IDs, reversal/refund state, and reconciliation evidence in an append-only ledger.
8. Refunds, disputes, transfer reversals, payout failures, and negative balances must be state-machine transitions in that same ledger. A reversal is not assumed successful merely because MORT requested it.

**Important:** separate charges and transfers is not escrow. It makes MORT the merchant of record for this flow and debits the platform balance for Stripe fees, refunds, and chargebacks. Stripe's Funds Segregation feature is documented as private preview; do not describe ordinary platform-balance funds as protected escrow or promise legal escrow treatment. Obtain Stripe and counsel confirmation of any holding/consumer-protection representations.

References:
- https://docs.stripe.com/connect/marketplace/tasks/accept-payment/separate-charges-and-transfers
- https://docs.stripe.com/connect/transfer-and-payouts
- https://docs.stripe.com/connect/risk-management

## 3. Use Accounts v2 for new marketplace recipients

The current implementation's v1 `type: express` creation path should not be activated as-is. For a new marketplace recipient integration, migrate to Accounts v2 and represent the teen/approved recipient as a **Recipient configuration**, not a Merchant configuration.

Proposed v2 intent (final field names/API version must be pinned and validated against the Stripe account's available GA API version):

- Create an Account with `configuration.recipient`.
- Request `configuration.recipient.capabilities.stripe_balance.stripe_transfers`.
- Set the required `dashboard` configuration explicitly when requesting `stripe_transfers`; Stripe documents `express` and `full` as supported values. Select only after confirming the recipient's appropriate experience and legal structure.
- Configure `defaults.responsibilities.losses_collector = application` and `defaults.responsibilities.fees_collector = application` where required by the chosen dashboard/configuration. This reflects the marketplace funds flow: MORT controls transfers, platform pricing, and negative-balance risk.
- Do not request the `configuration.merchant` or `card_payments` capability for a recipient that only receives transfers.
- Use Stripe-hosted/embedded Connect onboarding and embedded components so Stripe can collect and maintain KYC requirements. Do not build a custom identity document or bank-account collection form.
- Persist the Accounts v2 account identifier and capability status separately from legacy Accounts v1 identifiers. Do not reinterpret a v1 `charges_enabled` flag as v2 recipient transfer eligibility.
- Consume v2 account and capability update events, retrieve the authoritative account state from Stripe, and require `recipient.capabilities.stripe_balance.stripe_transfers.status = active` before initiating a transfer.
- Include the Express login experience only where required; use embedded Connect components for in-app status and support.

Do not guess or ship a preview API version. Pin a GA API version and compatible Stripe SDK/API adapter after Stripe confirms the account's supported versions and after sandbox tests pass.

References:
- https://docs.stripe.com/connect/accounts-v2
- https://docs.stripe.com/connect/accounts-v2/connected-account-configuration
- https://docs.stripe.com/connect/get-started-connect-embedded-components
- https://docs.stripe.com/connect/embedded-onboarding

## 4. Critical under-18 recipient requirement

MORT's own Guardian Mode consent is separate from Stripe's legal-guardian verification requirements.

Stripe's published US connected-account requirements page documents the `legal_guardian` Person relationship and `additional_tos_acceptances` for a minor account representative **in the context of accounts requesting the `card_payments` capability**. It says a minor representative must add a legal guardian before activation. MORT's intended design is a recipient-only Accounts v2 configuration requesting `stripe_transfers`, not `card_payments`. Do not assume that the published card-payments requirement automatically proves the complete requirements—or the approval status—for a recipient-only teen account. Obtain a written Stripe answer for the exact Accounts v2 configuration and MORT's business model. Where Stripe confirms a legal-guardian Person or acceptance requirement, implement that exact documented sequence and retain auditable completion state.

**Stripe Identity is not the teen age-verification solution.** Stripe Identity's current unsupported-use-case list prohibits verifying anyone considered a minor or under 16. That is separate from connected-account KYC/verification. MORT must use a separate age/school/identity review path for teens and confirm with Stripe which KYC requirements apply to the legal recipient and connected account; do not route teen verification documents through Stripe Identity or a custom Connect document form unless Stripe explicitly confirms the supported product and collection path.

This does **not** establish that every MORT teen can or should receive payouts through a Stripe connected account. Before enabling teen recipient onboarding, obtain written Stripe confirmation and legal advice addressing:

- Whether Stripe permits the exact MORT use case and age range (13–17) as connected-account recipients in the United States.
- Whether each teen is the connected-account holder/representative, whether a parent/guardian must be the legal representative, and what legal ownership and beneficial-owner declarations are required.
- The precise Persons API `legal_guardian` relationship and guardian Terms acceptance sequence, required identity/tax/bank information, and who must complete it.
- Whether guardian consent must be refreshed, what happens at age 18, and how account unlinking, guardian refusal, custody changes, or guardian unavailability affect payouts.
- Whether the platform's task types, task-completion hold, fees, refunds, disputes, tax reporting, and negative-balance obligations are acceptable to Stripe.
- Whether MORT's terms, privacy notice, safety policy, tax disclosures, and task eligibility rules require revision.

Never create a parent's account as a nominal substitute for a teen recipient, misstate the actual payee/beneficial owner, or route a teen's funds through an unrelated adult's account to evade Stripe requirements. If Stripe or counsel does not approve direct teen-recipient accounts, keep teen payouts disabled and design a lawful alternative with them; do not implement an unapproved workaround.

References:
- https://support.stripe.com/questions/us-connected-accounts-accepting-card-payments-verification-requirement-changes
- https://docs.stripe.com/connect/required-verification-information
- https://docs.stripe.com/connect/handling-api-verification

## 5. Server-side state and fail-closed invariants

A transfer can be initiated only when all of the following are true:

- Payment is confirmed succeeded by a verified, correctly-mode webhook event, not a client callback.
- The task is eligible, accepted, and server-confirmed complete; evidence/check-in and dispute policy have been satisfied.
- The recipient is still the task's selected recipient and the account belongs to that user under the MORT internal mapping.
- Age, guardian consent and any provider-mandated legal-guardian representation/acceptance are current and valid.
- Stripe's authoritative v2 recipient transfer capability is active; no past-due or disabled requirement blocks transfers.
- No open report, safety hold, dispute, refund, reversal, fraud signal, account restriction, or payout hold blocks release.
- The transfer amount is derived from server-side immutable ledger records. It is positive, within the captured amount, currency-consistent, and not already transferred.
- All release controls and provider approvals are explicitly enabled in the correct environment.

Webhook invariants:

- Separate platform and Connect webhook signing secrets.
- Verify signature against the raw request body.
- Enforce `livemode` against the configured environment.
- Idempotency and event leasing at the database layer; retry incomplete claims with 5xx, acknowledge only completed/ignored duplicates.
- Retrieve authoritative Stripe objects after thin/notification events rather than trusting event payload fields for account capability or money state.
- Reconcile Stripe balances, charges, refunds, transfers, reversals, and payouts against the internal ledger on a schedule.
- No client-side write may mark payment, transfer, or payout as successful.

## 6. Required implementation phases

### Phase A — design approval (blocking)

- Written Stripe account-team decision for minor recipients and MORT's exact US funds flow.
- Counsel's review of merchant-of-record status, minor payee/guardian representation, child labor/task eligibility, tax reporting, fee disclosures, refund/dispute rules, stored funds language, and all product terms.
- Select v2 configuration, dashboard access, responsibilities, API version, supported onboarding components, and webhook event destinations.
- Record platform risk/negative balance owner and provide fraud, dispute, reserve, and incident-response plans.

### Phase B — sandbox v2 implementation

- Add Accounts v2 recipient creation, embedded onboarding/session, status refresh, guardian requirement handling and webhook reconciliation.
- Add a new versioned DB contract for v2 account IDs/capabilities; preserve any legacy mapping, but do not create new v1 accounts.
- Add server-side transfer eligibility predicate and idempotent transfer worker; gate all transfer mutation on explicit sandbox controls.
- Keep payments/transfer/ refund/payout flags off by default and reject live credentials in sandbox workflows.
- Add provider-contract, unit, migration, and end-to-end sandbox tests for teen-with-guardian, teen-without-guardian, adult recipient (control), underage requirement past due, transfer capability inactive, account disabled, duplicate/out-of-order webhook, refund before transfer, refund after transfer, dispute, reversal, transfer failure, payout failure, and reconciliation mismatch.

### Phase C — controlled QA

- Configure QA-only Stripe sandbox keys and two distinct webhook secrets in a protected GitHub environment. Do not copy live keys into CI.
- Create test connected recipients only after the v2 onboarding path is implemented and provider-approved for sandbox.
- Capture genuine signed platform and Connect webhook events.
- Prove all negative cases stay blocked and positive cases release exactly once.
- Reconcile Stripe test balances and the MORT ledger.
- Save sanitized event IDs and test evidence, never PII, account documents, bank details, or secrets.

### Phase D — production launch review (separate approval)

- Confirm all legal/provider/store prerequisites.
- Apply reviewed production migrations and deploy the validated functions.
- Add production secrets through the protected operations workflow, never in source control, browser code, or chat.
- Verify webhook destinations and signatures in live mode without activating payments.
- Obtain a separate written release-owner authorization for each control flip. Keep a rollback switch ready.
- Start with a restricted pilot and a low risk/transaction limit only after all launch gates pass.

## 7. Current code gaps against this target

| Area | Current behavior | Required before activation |
|---|---|---|
| Connected account creation | v1 `type: express`, `capabilities.transfers` | Accounts v2 Recipient configuration and `stripe_transfers` capability |
| Onboarding | v1 Account Links custom hosted link | Stripe embedded onboarding/components and current v2 session API |
| Status | v1 `details_submitted`, `charges_enabled`, `payouts_enabled` | Authoritative v2 Recipient configuration capability and requirements |
| Minor guardian | v1 status parser only classifies requirement list strings containing "guardian" | Explicit legal guardian/Persons API and Terms acceptance evidence; provider state machine |
| Funds release | production controls disabled; no connected accounts or payments | validated hold/transfer/reversal/reconciliation system plus written approval |
| Provider QA | protected QA secrets and signed Connect event not yet proven | isolated test environment, real signed provider event, evidence matrix |
| Legal/operations | no written under-18 payout approval recorded | Stripe + attorney approval and updated MORT terms, support and incident response |

## 8. Explicit no-go conditions

Do not enable any of payments, connected onboarding, job funding, transfers, refunds, live mode, live owner approval, connected-account approval, or payout approval while any of the following is true:

- The provider has not confirmed whether the minor recipient model is permitted.
- The selected recipient API/onboarding path is still Accounts v1 or has not passed a complete v2 sandbox lifecycle.
- The account's v2 recipient transfer capability is not active.
- Guardian legal representation or Terms acceptance is missing or unverified where required.
- The task, evidence, dispute, recipient, amount, or ledger state is ambiguous.
- Webhooks are not signature-verified, idempotent, and reconciled.
- QA secrets, protected reviewers, or signed event evidence are missing.
- Written legal, Stripe, and release-owner approvals are missing.

**Decision:** keep Stripe HOLD. Production flags stay disabled. Migrate to Accounts v2 and obtain written approval of the teen-recipient structure before any connected account is created.
