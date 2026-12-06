# MORT Stripe Connect: guardian-owned account implementation decision

**Status:** implementation target recorded; engineering design is not yet safe to enable.  
**Date:** 2026-12-04  
**Scope:** United States marketplace recipients aged 13–17; guardian-owned Stripe connected accounts.  
**Integration target:** consolidated PR #148.  
**Production boundary:** no live activation, onboarding, charges, transfers, refunds, or payouts.

## 1. Provider direction received

MORT reports that a Stripe representative verbally approved the proposed MORT business model and funds-flow direction during a phone call. Stripe then sent written technical guidance stating that, for this U.S. teen-provider marketplace, the connected account must be legally owned and represented by a verified adult parent/legal guardian; the teen's service-provider profile remains in MORT and maps to that guardian-owned connected account.

The written guidance specifies:
- Express or Custom Connect; guardian as the legal account owner/representative.
- Guardian identity and Stripe agreement acceptance through Stripe's supported onboarding/Terms-of-Service flow.
- Guardian-owned or qualifying joint/custodial external bank account.
- MORT retains the teen's marketplace identity, task history, ratings, and eligibility outside Stripe.
- Server-side payment, transfer, refund, dispute, and payout controls.

Treat this as the implementation direction supplied by Stripe support. Preserve the original email, call date, representative identity, and any support case number in the provider-approval evidence record. The call/email is not permission to enable production money movement until the account team confirms the final exact API/account structure and the remaining platform/legal conditions.

## 2. Reconcile the current MORT proposal before coding the account owner

The current PR #148 implementation proposal provisions an Accounts v2 recipient account for a synthetic teen QA profile and stores the connected-account mapping by `user_id`. The older implementation also contains an Accounts v1 Express path. Neither model can be assumed to satisfy the newly supplied instruction that the guardian—not the teen—is the legal owner of the connected account.

Stripe's public age-requirement guidance says Express and Custom accounts may be opened by people as young as 13 when a legal guardian is involved in onboarding. That public wording is not sufficiently precise to override the case-specific written instruction MORT received that the guardian must be the legal account owner. Obtain a written clarification from Stripe's account/support team on the exact account holder, representative, Person relationship, and legal owner fields for MORT's approved configuration before choosing the final API shape.

**Do not silently reinterpret a teen-owned recipient account as guardian-owned. Do not create a parent account as a nominal pass-through or misstate the beneficial owner/payee.**

## 3. Required MORT data model

The existing optional Guardian Mode link is not payment consent and must not be repurposed. Payment-specific guardian authorization must be a distinct, auditable relationship with independent consent and revocation semantics.

Implement a private, RLS-isolated mapping with these logical records (exact SQL names/types are to be established in a reviewed migration):

### Guardian payment authorization
- Teen user ID.
- `guardian_user_id`: the verified adult account owner and payment-consent actor.
- Guardian user ID.
- Guardian's verified adult status and identity-review reference (store status/reference only; do not store SSN, bank credentials, or identity-document images in MORT).
- Explicit payment-specific authorization version, immutable consent text/version, accepted timestamp, actor, and evidence source.
- Authorization state: pending, active, revoked, expired, or review_required.
- Revocation timestamp/reason and audit event.
- A verified adult/guardian eligibility check independent of a teen's optional Guardian Mode preferences.

### Connected account
- Stripe environment (test/live) and API generation.
- Stripe connected account ID, unique within environment.
- Legal account owner/representative MORT user ID (the guardian).
- Stripe account configuration/dashboard type and provider capability state.
- Onboarding and requirement snapshots with last synchronization timestamp.
- No teen PII or guardian KYC data duplicated from Stripe beyond the minimum status/reference fields needed for MORT eligibility and audit.

### Teen-to-guardian recipient mapping
- Teen user ID.
- Guardian user ID.
- Connected-account record ID.
- Payment-specific authorization record ID.
- Effective date, revocation/expiry, and audit history.
- Unique active mapping policy must prevent ambiguous recipients; a guardian account may be shared only if Stripe explicitly permits the arrangement and MORT's policy authorizes it.

All mapping, consent, ownership, and financial tables remain in a non-exposed private schema with service-only mutation RPCs. Clients must never choose or submit the Stripe account ID, owner ID, transfer destination, amount, fee, or payout state.

## 4. Required lifecycle

1. Teen requests payment setup from MORT. This is separate from enabling Guardian Mode.
2. MORT identifies an eligible guardian under its own verified account and requires explicit payment-specific guardian authorization. No implicit consent from an existing Guardian Mode link.
3. Guardian signs into their own MORT adult account and completes the payment-specific authorization flow. The guardian must be the actual person accepting the Stripe account agreement.
4. Server provisions the Stripe connected account in the guardian's legal identity using the exact Stripe-approved account type/configuration. Stripe-hosted or embedded onboarding collects identity, tax, and bank details; MORT must not collect/store those raw details.
5. Server persists the account as owned by the guardian and creates the teen-to-guardian recipient mapping only after Stripe's authoritative account state and MORT's consent checks pass.
6. MORT eligibility checks ensure the teen is still eligible, the guardian authorization is current, the mapping is unique and active, and the connected account remains transfer-capable.
7. At age 18, guardian unlink/revocation, account closure, custody changes, or guardian unavailability, freeze new transfers and require a documented transition path. Never silently transfer account ownership or substitute another adult.

## 5. Funds-flow safeguards

The Stripe support email describes separate charges and transfers. This remains subject to the final provider-approved platform configuration and legal/finance review.

- Adult customer charge is created server-side on MORT's platform account only when the payment feature is separately approved and enabled.
- Payment success comes only from a verified webhook, never a client redirect.
- Funds held in a platform Stripe balance are not escrow and must not be described to users as protected escrow.
- MORT must not assume it can hold proceeds pending task completion or a dispute window without Stripe's explicit confirmation and qualified legal review.
- Transfer destination is resolved server-side from the active teen-to-guardian mapping. The client cannot supply it.
- Transfer amount and fee derive from immutable server-side ledger records.
- Transfer requires confirmed task completion, evidence/check-in requirements, completed safety/dispute checks, no open report/fraud hold/refund/dispute, active guardian authorization, and Stripe's authoritative transfer capability.
- Transfers are idempotent and reconciled against Stripe. Refunds, reversals, disputes, negative balances, payout failures, and chargebacks are explicit state transitions.
- Manual payouts are a payout scheduling control only; they do not prevent a platform transfer to a connected account.

## 6. Implementation phases and acceptance

### Phase A — account-structure confirmation
- Obtain Stripe's written answer confirming whether the guardian is the connected-account holder, account representative, or both for the exact Express/Custom API path MORT will use.
- Confirm whether Stripe's current Accounts v2 recipient-only configuration is compatible with the guardian-owner instruction. Do not assume it is.
- Confirm guardian Person/relationship fields, agreement acceptance, external account ownership, tax reporting, and the account's payee/beneficial-owner treatment.
- Confirm platform responsibility for charges, fees, refunds, disputes, negative balances, reserves, transfer timing, and any task-completion holding period.
- Retain the original email and support case evidence.

### Phase B — schema and service implementation
- Add payment-specific guardian authorization and guardian-owned connected-account records in a reviewed migration.
- Migrate all server RPCs to use guardian owner IDs for Stripe account creation/onboarding/status and to resolve teen payouts only through an active authorized mapping.
- Add strict ownership checks at account creation, onboarding-link generation, status synchronization, webhook processing, transfer preparation, and payout status.
- Remove/retire teen-owned account provisioning after migration and compatibility review; do not create duplicate v1/v2 accounts.
- Keep all production controls false by default and make missing consent/mapping/provider state fail closed.

### Phase C — sandbox QA
- Use synthetic teen and guardian fixtures only.
- Test guardian not linked, link revoked, no payment-specific consent, guardian under 18, guardian unverified, wrong owner, duplicate active mapping, teen ineligible, account requirements due, transfer capability inactive, webhook replay/out-of-order delivery, refund, dispute, reversal, transfer failure, payout failure, age-18 transition, and guardian unlink.
- Assert no Stripe account is created for a teen identity and no transfer is possible without an active guardian-owned mapping.
- Capture signed sandbox webhook evidence and reconcile all test balances/ledger rows.

### Phase D — production review
- Obtain final Stripe written approval and qualified legal/finance approval.
- Complete security review, staff operations, support/dispute coverage, tax and consumer disclosures, and app release QA.
- Only a separately approved release process may change production flags. This ADR grants no production authorization.

## 7. Current state and explicit non-actions

- PR #148 is the single integration target and remains a draft.
- The current branch's teen-keyed Accounts v2 recipient proposal is superseded. PR #148 now contains a PR-only migration and code path for guardian-owned Express accounts, separate payment authorization, teen recipient mapping, and server-side transfer resolution. It has not yet passed isolated migration replay or provider sandbox QA.
- Production Stripe controls were previously observed disabled. Recheck immediately before any future change.
- Do not deploy migrations or Edge Functions, change production flags, create real connected accounts, charge customers, transfer funds, or pay out funds as part of this work.
- Existing Android AAB remains untouched.
- Production still uses the prior `user_id`-keyed schema and has not been changed. PR #148's proposed migration adds the guardian payment authorization and teen recipient mapping. It remains unmerged, unapplied, undeployed, and unverified until exact-head CI, isolated migration replay, sandbox QA, and provider/legal review pass.
