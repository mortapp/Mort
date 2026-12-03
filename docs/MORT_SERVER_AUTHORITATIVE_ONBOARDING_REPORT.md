# MORT Server-Authoritative Onboarding Report

Updated: 2026-12-03

## Policy correction — Guardian Mode required

The earlier report described Guardian Mode as optional. That product assumption is superseded. Guardian Mode is required for every teen account using MORT. A teen must have an active, eligible, mutually accepted guardian link with current consent before onboarding completion and marketplace access.

A skipped, declined, expired, revoked, or ineligible guardian connection must fail closed and leave the teen in a restricted setup/account-support state. The required predicate must be checked server-side across onboarding completion and every marketplace action; Flutter/web route guards are supplementary.

Per-job guardian approval is separate and is not automatically required for every gig solely because Guardian Mode enrollment is mandatory.

## Existing implementation gap

The currently documented/implemented onboarding stores an optional Guardian Mode choice, supports skip, and allows unlink without restricting ordinary teen account access. Existing QA explicitly verifies that behavior. Those paths conflict with the corrected product policy and must be replaced before release.

Required remediation:
1. Make active eligible guardian connection and both parties' consent a mandatory server-side onboarding completion predicate for teen accounts.
2. Deny skip/complete paths for teens without an active guardian connection.
3. Make unlink/revoke/expiry/ineligibility return the teen to a restricted state and deny marketplace operations until re-linked.
4. Audit every teen marketplace RPC, Edge Function, and relevant RLS path for the same predicate.
5. Update Flutter and web onboarding, routing, error states, and recovery UX.
6. Replace optional-guardian QA with positive and negative required-link regression tests, including replay, revoked link, ineligible guardian, guardian account suspension, consent withdrawal, age-out, and attempts to bypass through direct RPCs.
7. Obtain legal review of guardian eligibility, consent authority, age-out, and jurisdiction coverage.

Do not mark the required-guardian policy implemented until these checks pass on the exact production-bound commit.
