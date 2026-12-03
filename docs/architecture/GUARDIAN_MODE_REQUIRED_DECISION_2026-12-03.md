# Proposed Guardian Mode Policy Change — Not Approved

**Status: NOT APPROVED. Do not implement or treat this proposal as the product policy.**

The mandatory-Guardian proposal in this document is not an approved MORT product decision. It conflicts with the currently deployed and approved product policy: Guardian Mode is optional, teen-controlled, mutually consented, and unlinkable under the existing guardian-link lifecycle.

The production migration `20261203142405_guardian_optionality_unlink_legacy_consent` was applied on December 3, 2026 to restore optional Guardian Mode behavior. The consolidated implementation must preserve that contract.

## Current approved policy

- Guardian Mode is optional by default and is a support relationship, not a requirement for ordinary teen marketplace access.
- Linking requires explicit invitation and acceptance, with eligibility and consent enforced server-side.
- A teen may unlink the guardian relationship; guardian-imposed restrictions are cleared only when appropriate, and staff restrictions are preserved.
- Per-job guardian approval is a separate, job-specific requirement. It must not be inferred from the existence or absence of a Guardian Mode link.
- Guardian visibility remains least-privilege and purpose-limited; it does not expose private messages, exact location, identity documents, payout credentials, or staff/admin data.
- Guardian Mode is not Stripe's legal representative, account owner, payout owner, or connected-account authority.

## Reconsideration requirements

A future mandatory-link proposal requires an explicit product-owner decision, documented legal review of guardian eligibility/consent/age-out/jurisdiction requirements, updated privacy and safety analysis, a migration/remediation plan for existing teen accounts, and server/client acceptance criteria. None of those approvals is represented by this document.

## Implementation boundary

No mandatory-Guardian enforcement is authorized by this proposal. Keep the existing optional-consent behavior and its production regression coverage.
