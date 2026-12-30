This is MORT SECURITY & TEEN SAFETY ENGINEER. This audit updates the 2026-12-23 findings against PR #155 and the fixes on this branch. It does not claim a live production catalog review.

# Updated security audit

Date: 2026-12-30
Reviewed heads: Mort #153 `bccbf006`, #154 `7a01e48a`, #155 `7d875a3a`, #156 `cb097af2`, mort-web #49 `3e87f725`, mort-web #51 `fbe35082`.

## Finding status

| ID | Severity | Status | Evidence |
|---|---|---|---|
| H-01 | High | VERIFIED COMPLETE on isolated databases after this branch | Teen session could previously set `mort.internal_update` and change `guardian_setup_status`. After the fix, the write is denied and the stored value stays `not_started`. |
| H-02 | High | VERIFIED COMPLETE on isolated databases | Client DOB updates fail. Server onboarding RPC wrote `2011-05-01` for a school-email teen on the generic chain. |
| H-03 | High | VERIFIED COMPLETE on both isolated databases for eligibility | Generic and replica `get_ad_eligibility` denied teen and unknown-DOB rewarded ads and allowed an eligible adult. Replica still has no Spark grant RPC; that skip is not a pass. |
| H-04 | High | IMPLEMENTED BUT UNVERIFIED | Flutter prefers the production pause RPC. Pending SQL wraps `set_teen_pause`. Device and live catalog checks were not run. |
| H-05 | High | INCOMPLETE | Two schemas remain. This branch added generic onboarding compatibility only. |
| H-06 | High | VERIFIED COMPLETE on the replica replay | `private.is_eligible_guardian_of` exists after `20261203142300`. |
| H-07 | High | BLOCKED BY EXTERNAL APPROVAL | Pending production SQL, including this branch's files, is not applied to production. |
| M-01 | Medium | VERIFIED COMPLETE for personalized-ad serving on the generic chain | Eligibility now always returns `request_non_personalized = true`. Consent readiness is still a client-writable preference, so ad display still depends on that flag. Ads remain off by default. |
| M-02 | Medium | VERIFIED COMPLETE on the replica | Helper returns false when `p_recipient` is not `auth.uid()`, and true for the signed-in eligible guardian. |
| M-03 | Medium | IMPLEMENTED BUT UNVERIFIED | Config declaration exists. Deployed gateway flag was not read. |
| M-04 | Medium | VERIFIED COMPLETE on both isolated databases | Adult staff grant authorized; minor staff grant denied. |
| M-05 | Medium | IMPLEMENTED BUT UNVERIFIED | `is_admin()` rebind is in source. Live admin grants were not inspected. |
| M-06 | Medium | IMPLEMENTED BUT UNVERIFIED | mort-web PR #52 revokes the client grant. Production apply of that migration was not performed. |
| M-07 | Medium | IMPLEMENTED BUT UNVERIFIED | `send-push` requires a bearer and binds non-service callers to their own recipient. Deployed secret was not inspected. |
| M-08 | Medium | IMPLEMENTED BUT UNVERIFIED | RTDN still requires the shared header. When `MORT_GOOGLE_PLAY_RTDN_AUDIENCE` is set, it also verifies a Google ID token. The audience is not configured here. |
| M-09 | Medium | IMPLEMENTED BUT UNVERIFIED | Generic team-hustle RLS is in source. |
| M-10 | Medium | BLOCKED BY EXTERNAL APPROVAL | Hosted Auth confirmation and leaked-password settings need dashboard access. |
| L-01 | Low | IMPLEMENTED BUT UNVERIFIED | Flutter web now uses `MortSecureSessionStorage` instead of `SharedPreferencesLocalStorage`. Browser runtime was not exercised. |
| L-02 | Low | NOT APPLICABLE as a defect to close by revoking anon | Flutter calls `get_release_mode_status` before sign-in. The RPC returns release booleans, not user rows. |
| L-03 | Low | INCOMPLETE | Deep-link schemes still differ by client. |
| L-04 | Low | INCOMPLETE | `ios/MORTIOSV8/Config.swift` still commits a publishable key. That tree is not the Flutter production client. |
| L-05 | Low | VERIFIED COMPLETE in source | Sensitive placement names include both Flutter and legacy SQL names. |

## Teen-safety findings

| ID | Status |
|---|---|
| TS-01 guardian setup self-assertion | VERIFIED COMPLETE on isolated databases |
| TS-02 pause split | IMPLEMENTED BUT UNVERIFIED |
| TS-03 teen rewarded ads | VERIFIED COMPLETE on generic chain; production RPC absent on replica |
| TS-04 school email is not enrollment proof | Open copy control |
| TS-05 adult verification is not a safety guarantee | Control present; provider live state unverified |
| TS-06 child-safety operations | BLOCKED BY EXTERNAL APPROVAL |
| TS-07 minor staff evidence roles | VERIFIED COMPLETE for the staff-role helper age check |
| TS-08 message safety stack split | INCOMPLETE across schemas |
| TS-09 safety tools remain free | Not re-proven on device |
| TS-10 Safety Ping unlink privacy | Helper bind verified on replica |

## New defect found on #155

PR #155 commits `949be79b` and `7d875a3a` converted personal-email minors to Adult. That contradicted `docs/MINIMUM_AGE_AND_HYBRID_IDENTITY_POLICY.md`, which requires ages 13-17 to remain teens and rejects a minor with a personal email. This branch restores that rule.
