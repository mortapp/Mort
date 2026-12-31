# STRIPE_COMPLIANCE_BLOCKERS.md

**Date:** 2026-12-23  
This register separates engineering leftovers from external Stripe and legal blockers. Nothing here is a fabricated approval.

## Engineering blockers

| ID | Blocker | Status |
| --- | --- | --- |
| E1 | Production-baseline Stripe port is source-only and still needs independent review before any production apply. | Open |
| E2 | Full Docker production-replica acceptance (`scripts/qa/replica/build-and-test.sh`) was not available on this VM. | Open |
| E3 | Hosted sandbox E2E requires `QA_*` secrets and a v2 thin event destination. | Open |
| E4 | Negative-balance recovery has local classification/SQL recording, but no hosted insufficient-funds sandbox proof. | Open |
| E5 | Reconciliation worker is implemented; no scheduled hosted run or two-person review drill has been executed. | Open |
| E6 | Adult-account transition after age 18 is frozen in the ledger; product/legal copy and adult onboarding UX still need review. | Open |
| E7 | PR #150 / #151 / #152 remain separate `main`-based branches and are not merged into this payment branch. | Open |
| E8 | Production Edge Functions for guardian Connect, reversals, and reconciliation are not deployed. | Open |

## External Stripe underwriting / policy blockers

| ID | Blocker | Why it is external |
| --- | --- | --- |
| S1 | Written confirmation of guardian-owned minor-provider Accounts v2 configuration (account holder, representative, Person relationship, legal owner). | Stripe support email/call is implementation direction, not final account-team approval. |
| S2 | Whether one guardian connected account may be mapped to multiple teens. | Current code fail-closes multi-teen mapping until Stripe approves it. |
| S3 | US business entity vs individual platform account. | Platform legal-entity type affects Connect, tax, and loss liability. |
| S4 | Platform responsibility for losses under `losses_collector: "application"`. | Negative-balance handling is implemented; Stripe must confirm reserve/debit authority. |
| S5 | Hold duration / non-escrow treatment of platform balances. | Funds must not be described as escrow; any completion hold needs Stripe confirmation. |
| S6 | 1099-K / tax reporting for guardian payees vs teen marketplace earnings. | Tax reporting design is not an engineering toggle. |
| S7 | Live Connect, charges, transfers, refunds, and payouts. | Requires Stripe live enablement plus MORT owner approval. |

## Legal counsel blockers

| ID | Blocker |
| --- | --- |
| L1 | Guardian payment-consent copy (v2) still requires qualified legal review before release. |
| L2 | State child-labor and minor-contracting rules for paid local work. |
| L3 | Guardian duty to handle teen funds after payout to the guardian bank account. |
| L4 | Age-18 transition: teen becomes an adult provider; silent ownership transfer is forbidden and the adult-account path needs counsel review. |
| L5 | Dispute, refund, and reversal disclosures to adult posters and guardians. |
| L6 | Privacy treatment of connected-account status vs KYC data that must remain at Stripe. |

## Explicit non-approvals

- No Stripe underwriting approval is claimed.
- No legal opinion is claimed.
- No production payment flag was turned on.
- No live connected account, charge, transfer, refund, or payout was created.
