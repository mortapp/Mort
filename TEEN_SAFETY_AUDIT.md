# MORT Teen Safety Audit

**Audit date:** 2026-12-23  
**Population:** teens ages 13–17  
**Rule used throughout:** do not invent safety guarantees the platform cannot enforce, and do not add new collection of sensitive personal information.

MORT can restrict accounts, hide exact locations, scan job-context messages, and record reports. It cannot dispatch emergency services, prove a guardian is a legal parent, prove school enrollment from an email domain, or complete mandatory legal reporting by itself.

## Lifecycle review

| Stage | Documented intent | What source actually enforces | Gap |
|---|---|---|---|
| Under-13 block | Under 13 cannot use MORT | Password-guard signup DOB checks; onboarding age RPCs; mort-web signup rejects age &lt; 13 | Hosted Auth trigger/dashboard settings unverified |
| Teen 13–17 / adult 18+ | Role follows age | Onboarding RPCs and completion triggers | Generic-chain DOB rewrite was possible; fixed in this branch, not yet proven on production |
| School email | Affiliation signal only | Confirmed auth email on an approved domain; RPC metadata says marketplace access is not granted | Domain match is not enrollment proof |
| Adult/business verification | Labels, not a safety guarantee | UI disclaimers; business submit fail-closed; intake closed until second approval | Production identity provider is not shown as live in this repo |
| Guardian relationship | Invite, accept, unlink; teen stays in control | Invite hash, accept rate limit, unlink cleanup, age-18 revocation worker in prior migrations | `is_eligible_guardian_of` body missing from repo; `guardian_setup_status` was client-writable |
| Guardian pause | Guardian can pause apply/message | Production uses `guardian_paused`; clients still expose `set_teen_pause` | Split control plane |
| Communication | Job-context only; blocks; scans | Flutter sends through `send_safe_message_v2`; production scanner migrations exist on the baseline chain | Generic chain and production scanner stacks differ |
| Report and block | Free, first-class | Safety RPCs; direct report/block inserts revoked in later hardening | Live grant state unverified |
| Evidence preservation | Hold and restrict copies | Incident preservation tables and runbook | Staffed review process is operational, not proven by code |
| Moderation | Authorized adult review | Staff RPCs and queues exist | No DB rule that a reviewer is 18+ |
| Disputes / appeals | Human review | Ban appeals and payment dispute tables | Staffing unverified |
| Suspicious activity | Trust signals | Trust events and session flags exist | Not a complete fraud platform |
| Privacy | Minimize teen data | Directory omits DOB; exact job location is gated; guardian summary is narrowed | Dual schema makes the live projection hard to attest |
| Retention / deletion | Category retention and holds | Account deletion RPCs and legal-hold language exist | Backup and production deletion jobs unverified here |
| Ads | Teens get conservative, non-personalized treatment; no teen rewarded ads | Ads default off; teen NPA on server; rewarded teen path now denied in this branch | Consent readiness is still a client-writable preference |

## Findings

### TS-01 — Guardian setup status could be self-asserted

- **Severity:** High
- **References:** pending production migration D5; production ACL dump 2026-11-16; mort-web column grant
- **Impact:** A teen could display or satisfy a “linked” guardian state without a real accepted invitation.
- **Remediation:** Column revoke + trigger in `20261223160000_teen_ads_profile_and_ping_guards.sql`
- **Status:** fixed in repo; production apply unverified

### TS-02 — Guardian pause may not hit the production enforcement flag

- **Severity:** High
- **References:** Flutter/Expo `set_teen_pause`; production `mort_set_guardian_pause_v1`
- **Impact:** Documented Guardian Mode pause can fail open if a client writes the legacy column while apply/message checks the production column.
- **Remediation:** Unify pause write and enforcement.
- **Status:** open — assigned to backend and client owners

### TS-03 — Teen rewarded ads and Spark were available on the teen profile path

- **Severity:** High for the documented ads rule
- **References:** `docs/ADS_AND_IAP_SAFETY.md`; teen profile mounts Spark; `get_ad_eligibility` ignored format
- **Impact:** If ads are enabled, teens could see rewarded ads. Safety features remain unpaywalled; this is an advertising-rule failure, not a safety-paywall failure.
- **Remediation:** Server, Flutter, and Swift now deny teen/unknown rewarded ads. Spark hides unless role is adult.
- **Status:** fixed in repo

### TS-04 — School email is not school verification

- **Severity:** Low if copy stays honest; High if product copy claims enrollment proof
- **References:** `request_school_email_affiliation` and trust-signal metadata
- **Impact:** A confirmed school-domain email shows affiliation only.
- **Remediation:** Keep public copy aligned with “what was not checked.”
- **Status:** open as a copy/compliance control; no code change

### TS-05 — Adult verification is not a safety guarantee

- **Severity:** Informational / required honesty
- **References:** Flutter trust/safety disclaimers; intake closed until second approval
- **Impact:** A verified badge does not prove a job is safe.
- **Remediation:** Keep disclaimers. Do not collect identity documents while intake is closed.
- **Status:** control present in source; live provider state unverified

### TS-06 — Child-safety operations are not fully operable from the repository

- **Severity:** High for launch claims; not a newly introduced code bug
- **References:** `docs/CHILD_SAFETY_RESPONSE_RUNBOOK.md`; `docs/CHILD_SAFETY_OPERATIONAL_ESCALATION.md`
- **Impact:** No designated adult child-safety contact, no verified NCMEC pipeline, and no implemented adult-reviewer attestation. The runbook correctly refuses to invent those.
- **Remediation:** Operational and legal work. Do not claim these are live.
- **Status:** open — assigned to operations and legal
- **External blockers already named in repo:** `DESIGNATED_ADULT_CHILD_SAFETY_CONTACT`, `ADULT_SAFETY_OPERATOR_VERIFICATION_PROCESS`

### TS-07 — Minors are not technically barred from staff evidence roles

- **Severity:** Medium
- **References:** role assignment tables; child-safety standards
- **Impact:** Policy says a minor must never review CSAE/CSAM-adjacent evidence. Schema does not enforce 18+.
- **Remediation:** Age gate on sensitive role grants plus HR attestation.
- **Status:** open — assigned to trust-and-safety and backend

### TS-08 — Message safety stacks differ by migration chain

- **Severity:** Medium
- **References:** generic `classify_message_safety`; production baseline scanner migrations from 2026-11-14
- **Impact:** A generic-chain deploy may not have the production trigger scanner and moderation queue.
- **Remediation:** Merge the production scanner into the canonical chain.
- **Status:** open — assigned to backend

### TS-09 — Safety tools remain free in the reviewed client paths

- **Severity:** Informational
- **References:** Flutter `monetization_safety_test.dart`; safety RPCs do not check membership
- **Impact:** Report, block, Safety Ping, and basic Guardian Mode are not behind Plus/Premium in the reviewed code.
- **Status:** confirmed by Flutter unit test on this branch

### TS-10 — Safety Ping copy and unlink privacy

- **Severity:** Low residual
- **References:** Dec 3 migration redacts Safety Ping notifications after unlink; helper now binds to `auth.uid()`
- **Impact:** After this branch, a signed-in user should not probe another recipient’s ping visibility through the helper. Live policy apply is unverified.
- **Status:** helper bind fixed in repo

## Advertising and privacy decisions

Existing decisions respected:

- Ads default off (`ADS_ENABLED=false`, Expo `EXPO_PUBLIC_ADS_ENABLED=false`).
- Teens receive non-personalized treatment in `get_ad_eligibility`.
- Safety screens stay on the sensitive-placement denylist.
- Android advertising ID permissions are removed.
- Product analytics remain opt-in in the Flutter client.
- This audit did not enable ads, ATT prompts, or new trackers.

Inconsistencies flagged, not silently rewritten:

- Consent readiness is still a user-writable preference.
- Flutter UMP is called with `underAgeOfConsent: false` even when the user may be a teen.
- Personalized-ad opt-out exists as a settings toggle rather than a consent-SDK result.
- Dashboard banners are placement-gated in Flutter (`job_feed` / adult dashboard), but live ad fill was not observed.

## Data minimization

No new sensitive fields were added. Verification intake remains closed until second approval. School affiliation continues to use the existing confirmed auth email rather than a second school mailbox. This audit did not add ID, biometric, or precise-location collection.

## Safety guarantees this platform cannot make

- MORT is not an emergency service.
- A guardian link is not proof of legal guardianship.
- School-domain email is not proof of enrollment.
- Adult or business verification is not a promise that a job or person is safe.
- Message scanning reduces some unsafe content; it does not catch every grooming or off-platform attempt.
- Report intake is not the same as a staffed 24/7 review queue or a legal reporting pipeline.
