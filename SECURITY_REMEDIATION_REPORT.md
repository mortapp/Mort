# MORT Security Remediation Report

**Date:** 2026-12-23  
**Branch:** `cursor/security-teen-safety-audit-782c`  
**Constraint:** defensive fixes only. No protection was weakened to make a test pass. No remote database was migrated.

## Fixed in this change

### 1. Teen rewarded-ad and Spark denial

**Findings:** H-03, TS-03, L-05

**Changes:**

- `supabase/migrations/20261223160000_teen_ads_profile_and_ping_guards.sql` replaces `get_ad_eligibility` so rewarded format is denied for teen role, missing DOB, or age under 18. Sensitive placement names now include both the old SQL names and the Flutter names.
- The same migration replaces `grant_mort_spark_reward` so teen / under-18 / unknown-DOB callers receive `rewarded_ads_disabled_for_teens`.
- Flutter `AdMobService.rewardedDecision` fails closed unless the caller is known not to be a teen.
- Flutter Spark UI renders only for `UserRole.adult`.
- Swift `AdMobService.decision` denies rewarded ads when `teenOrUnknown` is true (the default).

**Why this is in scope:** `docs/ADS_AND_IAP_SAFETY.md` already decided that rewarded ads stay off for teens pending legal review. Expo already enforced that rule. The production Flutter/server path did not.

**Retest:** Flutter monetization and Spark contract tests passed. Node contract test passed. Migration was not applied to any database.

### 2. Guardian setup status and date-of-birth client writes

**Findings:** H-01, H-02, TS-01

**Changes:**

- Revoke `UPDATE` on `guardian_setup_status`, `dob`, and `date_of_birth` from `anon` and `authenticated` when those columns exist.
- Add `protect_profile_eligibility_fields()` as a `SECURITY INVOKER` trigger so a future table-level grant still cannot rewrite those fields from a client role.
- SECURITY DEFINER onboarding and guardian RPCs continue to write as the function owner.

**Retest:** Node contract test asserts the revoke and trigger text. Live PostgREST denial was not run.

### 3. Safety Ping visibility bound to the signed-in recipient

**Finding:** M-02

**Change:** `private.safety_ping_still_visible` now requires `p_recipient = auth.uid()` and evaluates eligibility for the signed-in user. The replacement runs only if both the helper and `private.is_eligible_guardian_of` already exist, so this migration does not invent the missing eligibility function.

**Retest:** Node contract test asserts the bind. Live policy evaluation was not run.

### 4. Verification provider webhook JWT declaration

**Finding:** M-03

**Change:** `supabase/config.toml` now declares `[functions.verification-provider-event] verify_jwt = false`, matching the HMAC provider contract.

**Retest:** Node contract test reads the config entry. The deployed gateway flag was not changed.

## Tests added

- `scripts/qa/security-teen-safety-guards.test.mjs`
- Flutter assertions in `test/monetization_safety_test.dart` and `test/mort_spark_contract_test.dart`

## Left open on purpose

| ID | Why it was not changed here |
|---|---|
| H-04 guardian pause split | Switching Flutter to the production pause RPC without a live schema check could break the remaining generic path. Assigned to backend + client owners. |
| H-05 dual schema | Requires a platform decision about the canonical production schema. |
| H-06 missing `is_eligible_guardian_of` | Inventing the function body could change production guardian behavior. Assigned to backend owners to commit the live definition. |
| H-07 pending production migrations | Applying them is a production operation and is forbidden in this task. |
| M-01 client-writable ad consent | Current product stores consent flags in `user_ad_preferences`. Changing that is a privacy-product decision, flagged rather than silently rewritten. |
| M-04 / TS-07 staff age gate | Needs the canonical DOB column and staff-role tables for the live schema. |
| M-06 mort-web column grant | That repository was reviewed read-only. |
| TS-06 operational child-safety blockers | Legal/ops work, not a code patch. |
| Issue #49 leaked-password protection | Hosted Auth setting; not changeable from this repo alone. |

## Cross-team assignments

| Finding | Responsible team |
|---|---|
| Guardian pause unification | Backend platform + Flutter + mort-web |
| Canonical schema and current RLS matrix | Backend platform |
| Commit `private.is_eligible_guardian_of` | Backend platform |
| Confirm pending baseline migrations | Backend operations |
| Ad consent SDK binding | Ads / privacy |
| Staff 18+ attestation | Trust and safety operations + backend |
| mort-web `guardian_setup_status` grant | mort-web owners |
| Hosted Auth confirmation and leaked-password protection | Backend operations |
| Designated child-safety contact and legal reporting path | Operations + legal |
| send-push and RTDN secret model | Backend operations / payments |

## Protections left intact

- Ads remain off by default.
- Safety tools remain free.
- Verification intake remains closed until second approval.
- Service-role keys remain server-only.
- Existing staff active-status checks were not relaxed.
- No RLS policy was dropped or broadened.
