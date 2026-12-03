# MORT Guardian Mode — Required Product Policy

**Decision:** Guardian Mode is required for every teen account using MORT. It is not an optional feature or an optional onboarding choice.

## Required access rule

- A teen must complete a mutually accepted Guardian Mode connection with an eligible adult guardian before the teen account can become marketplace-active.
- A teen without an active eligible guardian connection may access only the restricted guardian-setup, account-security, support, and legally required privacy/account-management paths. They may not browse or apply to gigs, message marketplace participants, accept/start/complete gigs, or access payout-related marketplace actions.
- The teen and guardian must each explicitly accept the connection. A skipped invite, expired invite, rejected invite, revoked connection, ineligible guardian, or missing consent does not satisfy the requirement.
- Unlinking or revoking the required connection returns the teen to the guardian-required restricted state. It must not silently leave the teen marketplace-active.
- Server-side authorization is authoritative. Hiding buttons or routing away in a client is not enforcement.
- Existing teen accounts without an active eligible connection must be placed into a restricted remediation state before public marketplace access.

## Guardian access boundaries

Required enrollment does not grant unrestricted surveillance. Guardian access remains least-privilege and purpose-limited. It does not automatically expose private messages, Support conversations, report evidence, exact location, identity documents, payout credentials, or staff/admin tools. All reads and notifications remain authorized, audited, and privacy-scoped.

## Per-gig approval is a separate control

A required Guardian Mode connection does **not** mean a guardian must approve every gig by default. A separate job/application approval requirement may be applied where the job policy, risk classification, jurisdiction, or legal review requires it. The teen's required guardian link and any per-gig approval are separate server-side predicates.

## Eligibility, age-out, and recovery

- Guardian eligibility and account status must be rechecked server-side when the link is created, accepted, used for access, and changed.
- If a link becomes invalid, revoked, or loses required consent, marketplace access fails closed until a new eligible guardian link is active.
- At the applicable age-out threshold (currently designed around age 18), guardian access must stop according to the reviewed age-transition policy; the teen's post-age-out account transition must not be blocked by an obsolete guardian requirement.
- Account recovery, guardian replacement, abuse reports, disputes, and staff overrides require audited, least-privilege workflows. Staff must not silently fabricate consent.

## Stripe separation

MORT Guardian Mode is a MORT safety/access relationship. It is not proof that Stripe accepts the guardian as a connected-account representative, payout owner, or legally authorized signer. Stripe's own written approval and onboarding flow remain separate.

## Launch gate

General release is blocked until the required-link rule is enforced consistently in Supabase RPCs/RLS/Edge Functions, Flutter, web, and QA; legacy skip/unlink paths are closed; and legal counsel approves the guardian eligibility, consent, age-out, and launch-jurisdiction model.
