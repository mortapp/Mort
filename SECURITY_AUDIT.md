# MORT Security Audit

**Audit date:** 2026-12-23  
**Auditor role:** Principal application security and teen-safety engineer  
**Repository:** `mortapp/Mort` at `main` (`b55d199f`) plus this branch  
**Method:** Source review, prior-audit reconciliation, related-repo read-only review, and local defensive tests. No production system was attacked. No exploit payloads were written or run. No remote migrations, secrets, or production configuration were changed.

This audit asks whether controls work, not merely whether they exist. Live production catalog state could not be re-queried from this environment; those limits are listed in `SECURITY_BLOCKERS.md`.

## Scope inspected

| Surface | What was reviewed |
|---|---|
| Flutter production client | Auth/session storage, routing, ads, uploads, messaging RPCs, guardian repository |
| Legacy Expo client | Direct table access, ads rules, session storage |
| Native iOS | `swift_mort/` ads and config; `ios/MORTIOSV8` committed publishable config |
| Static web | `web/` legal site and account-deletion page |
| Supabase | `supabase/migrations`, production-baseline migrations/recovery, `config.toml`, Edge Functions |
| Related repos | `mortapp/mort-web` (Next.js app + its own migrations), `mortapp/mort-workspace` (static prototype) |
| Prior decisions | `docs/FINAL_RLS_MATRIX.md`, `docs/MORT_ADVERSARIAL_SECURITY_REPORT.md`, `docs/ADS_AND_IAP_SAFETY.md`, `docs/SECURITY_AND_SAFETY.md`, `MORT_BACKEND_SAFETY_AUDIT_SESSION1-4.md`, GitHub issue #49 |

## Architecture note that changes every finding

MORT currently has **two backend shapes**:

1. **Generic migration chain** in `supabase/migrations`: `profiles.dob`, `guardian_connections`, `set_teen_pause`, `send_safe_message`.
2. **Production baseline** recovered from project `jxbnrkasktbhtiujkhay`: `profiles.date_of_birth`, `guardian_links`, `mort_set_guardian_pause_v1`, `mort_send_message`.

Flutter is pinned to production project `jxbnrkasktbhtiujkhay`, but several Flutter repositories still call generic-chain names (`guardian_connections`, `set_teen_pause`, `send_safe_message_v2`). Production `send_safe_message_v2` exists as a wrapper around `mort_send_message`. Guardian pause does not have that same confirmed bridge in the Flutter client.

`docs/FINAL_RLS_MATRIX.md` is a 2026-07-14 snapshot of an older project (`rakjydmgwwgtdislanbt`) and is not current production evidence.

## Confirmed controls that still hold in source

These were re-read in current source. They were not re-proven against the live production catalog.

- No service-role key in Flutter, Expo, Swift, or the static web client sources scanned.
- Flutter native sessions use secure storage; sign-out clears the persisted session.
- Profile role, verification, account status, and test-account flags are blocked from self-assignment by `protect_profile_sensitive_fields()`.
- Directory profile SELECT is column-limited; DOB is omitted from Flutter directory queries.
- Messaging send path is RPC-based (`send_safe_message_v2`), not a direct `messages` insert.
- Stripe webhook verification uses the Stripe signature and idempotent claim RPCs.
- Identity-verification webhook uses HMAC, timestamp freshness, and replay handling.
- Account-deletion worker requires a shared secret and fails closed.
- Support internal authorization is service-role only and fail-closed (`20261205045000`).
- Staff helper `private.has_staff_role` requires an active, unblocked profile (`20261203150000`).
- Verification evidence intake stays closed until a second approval (`20261204003000`).
- Ads default off; Android advertising-ID permissions are removed; cleartext is disabled.
- Source secret extraction scan passed on this branch: 2,419 files, 0 findings.

## Findings

Severity uses Critical / High / Medium / Low. Status is `fixed`, `open`, or `assigned`.

### H-01 — Client-writable `profiles.guardian_setup_status`

- **Severity:** High
- **Component:** Supabase `profiles` ACL / guardian trust
- **References:** `supabase/production-baseline-migrations/20261116120000_onboarding_activation_and_staff_review_boundaries.sql` (D5); `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt`; `supabase/production-baseline-recovery/production-acl-2026-11-16.sql` still grants `UPDATE (guardian_setup_status)` to `authenticated`; `mort-web` migration `20261111_profiles_column_security.sql` also grants that column
- **How established:** Policy/ACL text. The pending production migration documents that a teen could assert `linked` without a guardian RPC. The 2026-11-16 production ACL dump still shows the grant. This audit did not re-query live production.
- **Impact:** A signed-in teen could mark guardian setup as linked without an accepted invitation, weakening guardian-trust displays and any gate that trusts that column.
- **Remediation:** Revoke client `UPDATE` on `guardian_setup_status` and reject non-server changes in a trigger. Applied in `supabase/migrations/20261223160000_teen_ads_profile_and_ping_guards.sql`.
- **Status:** fixed in this repository; production apply is unverified
- **Retest:** `node --test scripts/qa/security-teen-safety-guards.test.mjs` asserts the revoke and trigger text. Live PostgREST denial was not executed.

### H-02 — Stored date of birth writable on the generic chain

- **Severity:** High on a generic-chain database; lower on production if the 2026-11-16 ACL is still live
- **Component:** `public.profiles` eligibility
- **References:** `supabase/migrations/202607070001_initial_mort.sql` grants table `UPDATE` to `authenticated`; `protect_profile_sensitive_fields()` does not freeze `dob`; production ACL dump grants no `UPDATE` on `date_of_birth`
- **How established:** Grant and trigger text. Onboarding RPCs treat DOB as the age gate, but a direct table update could rewrite it if the column grant exists.
- **Impact:** Age-band tampering after first write: under-13 bypass is still blocked at signup, but a stored teen DOB could be moved across the 18+ boundary if the generic grants remain.
- **Remediation:** Revoke client `UPDATE` on `dob` / `date_of_birth` and add an invoker trigger that rejects later client changes. SECURITY DEFINER onboarding RPCs continue to write as owner.
- **Status:** fixed in this repository; production apply is unverified
- **Retest:** contract test asserts both column revokes and `date_of_birth_change_requires_server`.

### H-03 — Teen rewarded ads were not denied by the production Flutter/server path

- **Severity:** High for teen advertising policy
- **Component:** Ads eligibility, MORT Spark, Flutter teen profile
- **References:** `docs/ADS_AND_IAP_SAFETY.md` (“no rewarded ads for teens pending legal review”); `lib/ads.ts` already blocks teen rewarded ads in Expo; `supabase/migrations/20260708151850_add_monetization_tables.sql` `get_ad_eligibility` ignored `p_ad_format`; `flutter_mort/lib/features/teen/teen_profile_screen.dart` mounts `MortSparkSection`; `grant_mort_spark_reward` had no role/age check
- **How established:** Code path. Ads are off by default, so this is latent until `ADS_ENABLED=true`. The documented rule was not enforced on the production client or the eligibility RPC.
- **Impact:** If ads are enabled, a teen could be shown a rewarded unit and receive a cosmetic Spark grant.
- **Remediation:** Server denies rewarded eligibility and Spark grants for teen / under-18 / unknown DOB. Flutter and Swift fail closed unless the role is adult. Spark UI hides unless the profile role is adult.
- **Status:** fixed in this repository; production apply is unverified
- **Retest:** Flutter `monetization_safety_test.dart` and the Node contract test. Live ad serving was not exercised.

### H-04 — Guardian pause enforcement is split across clients and schemas

- **Severity:** High
- **Component:** Guardian Mode pause
- **References:** Flutter `guardian_repository.dart` calls `set_teen_pause`; Expo `lib/data.ts` and `app/guardian/teens.tsx` use `paused_by_guardian`; production recovery and `mort-web` use `mort_set_guardian_pause_v1` and `profiles.guardian_paused`; Dec 3 production migration clears `guardian_paused` on unlink
- **How established:** Cross-file RPC and column comparison. Flutter defines `setTeenPause` but no Flutter UI currently calls it. Expo UI still uses the legacy pause column.
- **Impact:** A guardian using a client wired to the legacy RPC may not pause the production apply/message flag. Docs claim guardians can pause teen activity.
- **Remediation:** One canonical pause RPC and one enforcement flag on every client. Do not keep `set_teen_pause` as a second control plane.
- **Status:** open — assigned to backend + Flutter/web client owners
- **Retest:** not fixed in this PR, because switching Flutter to a production-only RPC without a live schema check could break the remaining generic path.

### H-05 — Dual schema / client contract drift

- **Severity:** High
- **Component:** Cross-platform authorization
- **References:** Flutter reads `guardian_connections`; production recovery uses `guardian_links`; Flutter `README` pins `jxbnrkasktbhtiujkhay`; generic migrations remain the local replay chain
- **How established:** Repository and RPC names in Flutter versus production recovery SQL and `mort-web`.
- **Impact:** A control proven on one chain can be absent or differently named on the other. Authorization tests that hit only one chain do not prove the other.
- **Remediation:** Declare one canonical schema, generate a current RLS/ACL matrix from that project, and make every client call the same RPC names.
- **Status:** open — assigned to backend platform owners
- **Retest:** source comparison only.

### H-06 — `private.is_eligible_guardian_of` is referenced but not defined in this repository

- **Severity:** High for auditability and replay; production behavior unknown
- **Component:** Guardian unlink and Safety Ping visibility
- **References:** `supabase/migrations/20261203142405_guardian_optionality_unlink_legacy_consent.sql` lines 38, 333, 349. No `CREATE FUNCTION private.is_eligible_guardian_of` exists in this repo, including production-baseline recovery.
- **How established:** Repository search. The migration header says it was applied to production `jxbnrkasktbhtiujkhay`, so the function may exist only on the hosted database.
- **Impact:** Guardian eligibility cannot be reviewed from source. A fresh replay of the Dec 3 migration cannot succeed unless the function is created out of band. This audit did not invent a replacement definition.
- **Remediation:** Commit the production function body, with tests, to the same chain that calls it.
- **Status:** open — assigned to backend owners
- **Retest:** `rg is_eligible_guardian_of` still finds only the three call sites.

### H-07 — Production-baseline security migrations remain pending approval

- **Severity:** High until apply state is proven
- **Component:** Onboarding, staff review, password attestation, job execution gate
- **References:** `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt` lists `20261116120000`, `20261116130000`, `20261121170000`
- **How established:** Repository ledger. Live apply state was not queried.
- **Impact:** Documented defects include staff activation without onboarding/legal gates, unreachable guardian activation, staff self-review, and client-writable guardian setup status.
- **Remediation:** Confirm whether those files are applied on `jxbnrkasktbhtiujkhay`. If not, review and apply through the normal production process. This audit did not apply them.
- **Status:** open — assigned to backend operations
- **Retest:** requires hosted catalog access.

### M-01 — Ad consent readiness is client-writable

- **Severity:** Medium
- **Component:** `user_ad_preferences`, Flutter `AdPreferencesScreen`
- **References:** RLS allows self insert/update; Flutter upserts `ads_consent_ready` and `personalized_ads_allowed` from local switches; `get_ad_eligibility` trusts `ads_consent_ready`
- **How established:** Policy and client write path. Server still forces non-personalized treatment for teens.
- **Impact:** A user can mark consent complete without a UMP/ATT result. Personalized ads for adults can be self-asserted.
- **Remediation:** Make consent readiness server-derived from the consent SDK result. Do not treat a settings toggle as consent evidence.
- **Status:** open — assigned to ads/privacy owners. Not silently changed, because the current product stores preferences in this table.
- **Retest:** source read only.

### M-02 — Safety Ping visibility helper accepted an arbitrary recipient

- **Severity:** Medium
- **Component:** `private.safety_ping_still_visible`
- **References:** `20261203142405`; grant execute to `authenticated`
- **How established:** Function body accepted `p_recipient` and returned guardian-eligibility for that pair.
- **Impact:** Boolean relationship leak between guardian and teen IDs. Notification content was not returned.
- **Remediation:** Bind the helper to `auth.uid()`.
- **Status:** fixed in this repository
- **Retest:** contract test asserts the `auth.uid()` bind.

### M-03 — `verification-provider-event` JWT mode was not declared

- **Severity:** Medium
- **Component:** Edge Function gateway config
- **References:** `supabase/functions/verification-provider-event/index.ts` documents `verify_jwt = false`; `supabase/config.toml` omitted the function
- **How established:** Config versus function comment.
- **Impact:** Dashboard drift could either block the provider webhook or expose an undeclared public endpoint. The SQL HMAC boundary remains the authenticity check.
- **Remediation:** Declare `verify_jwt = false` in `config.toml`.
- **Status:** fixed in repository config; deployed gateway setting unverified
- **Retest:** contract test reads `config.toml`.

### M-04 — Staff reviewers are not proven 18+ in the database

- **Severity:** Medium
- **Component:** Staff role assignment
- **References:** `docs/CHILD_SAFETY_OPERATIONAL_ESCALATION.md`; role tables record assignment, not age
- **How established:** Schema and policy docs. No trigger requires the assignee DOB to be 18+.
- **Impact:** A mistaken or compromised staff grant could put a minor on a sensitive-evidence path. Policy forbids that; code does not fail closed.
- **Remediation:** Require verified 18+ before sensitive staff roles. Operational attestation remains required.
- **Status:** open — assigned to trust-and-safety operations and backend
- **Retest:** source read only.

### M-05 — `is_admin()` and staff-role checks are not the same control

- **Severity:** Medium
- **Component:** Admin/staff authorization
- **References:** generic `is_admin()` uses `profiles.role = 'admin'`; production staff checks use `private.user_roles`; `mort-web` admin layout uses `requireRole(['admin'])` against `profiles.role`
- **How established:** Function and layout source.
- **Impact:** A moderator can be denied or allowed inconsistently across RLS, RPCs, and the web UI. UI checks are not the security boundary, but mixed staff models make review harder.
- **Remediation:** Use one staff-role helper for every staff read/write.
- **Status:** open — assigned to backend and mort-web owners
- **Retest:** source read only.

### M-06 — `mort-web` still grants `guardian_setup_status` updates

- **Severity:** Medium
- **Component:** Cross-repo profile ACL
- **References:** `mortapp/mort-web` `supabase/migrations/20261111_profiles_column_security.sql`
- **How established:** Read-only GitHub file review.
- **Impact:** If that migration is the live web-side ACL source, the D5 defect remains on the shared production project.
- **Remediation:** Align the web repo migration with the revoke in this PR. Do not apply from this audit.
- **Status:** assigned to mort-web / backend owners
- **Retest:** GitHub file read on 2026-12-23.

### M-07 — Push delivery trusts a shared invoke secret

- **Severity:** Medium
- **Component:** `supabase/functions/send-push`
- **References:** `send-push/index.ts` checks `x-mort-push-secret` and does not bind the caller to the target user
- **How established:** Function source. Gateway JWT is enabled, but the handler authorizes on the secret.
- **Impact:** Anyone holding the invoke secret can enqueue notifications. This is not an unauthenticated internet bug unless the secret leaks.
- **Remediation:** Restrict invokers to service role or an internal signer; rotate the secret if exposure is suspected.
- **Status:** open — assigned to backend operations
- **Retest:** source read only. The deployed secret was not accessed.

### M-08 — Google Play RTDN authenticity is a shared secret, not Pub/Sub identity

- **Severity:** Medium
- **Component:** `google-play-rtdn`
- **References:** `google-play-rtdn/index.ts`; purchase state is re-checked with Google
- **How established:** Function source. A forged notification cannot by itself grant an entitlement, but it can cause repeated provider lookups for known tokens.
- **Impact:** Abuse and replay churn if the RTDN secret leaks.
- **Remediation:** Verify Pub/Sub identity and claim events atomically.
- **Status:** open — assigned to payments/backend
- **Retest:** source read only.

### M-09 — Generic-chain team-hustle tables lack the production RLS/grant hardening

- **Severity:** Medium
- **Component:** `team_hustles`
- **References:** generic `20261114169900_private_schema_auth_helpers.sql` creates the tables; production baseline revokes direct SELECT and filters `location_notes`
- **How established:** Migration comparison.
- **Impact:** Local/generic databases can diverge from production privacy rules for team-hustle location notes.
- **Remediation:** Port the production revoke/RLS set into the canonical chain.
- **Status:** open — assigned to backend
- **Retest:** source comparison only.

### M-10 — Hosted Auth hardening is not visible in repo config

- **Severity:** Medium
- **Component:** Supabase Auth
- **References:** local `config.toml` has `enable_confirmations = false`; issue #49 records leaked-password protection disabled; Session 3 audit
- **How established:** Local config and prior production issue text. Hosted dashboard was not opened.
- **Impact:** Email confirmation and leaked-password protection may be weaker in production than the product copy implies.
- **Remediation:** Verify and set hosted Auth options. Do not treat local `config.toml` as production.
- **Status:** open — assigned to backend operations
- **Retest:** blocked; see `SECURITY_BLOCKERS.md`.

### L-01 — Flutter web and Expo session storage are weaker than native Flutter

- **Severity:** Low
- **Component:** Session storage
- **References:** Flutter web `SharedPreferencesLocalStorage`; Expo Supabase session in AsyncStorage
- **Impact:** Browser or backup extraction of session material. Native Flutter uses secure storage.
- **Remediation:** Keep Flutter web preview-only; move any revived Expo client to Secure Store.
- **Status:** open — assigned to client owners
- **Retest:** source read only.

### L-02 — Anonymous runtime-status RPC

- **Severity:** Low
- **Component:** `get_runtime_feature_status` / `get_release_mode_status`
- **References:** issue #49; generic grants to `anon`
- **Impact:** Unauthenticated clients can read release/maintenance booleans. No user rows are returned.
- **Remediation:** Keep only if the public site needs it; otherwise revoke `anon`.
- **Status:** open — product decision, assigned to backend
- **Retest:** source and issue text only.

### L-03 — Deep-link schemes differ by client

- **Severity:** Low
- **Component:** OAuth redirects
- **References:** Flutter `com.mortapp.mobile://`; Expo/Swift `mort://`
- **Impact:** Redirect allowlists can drift. Flutter rejects unexpected schemes.
- **Remediation:** One production scheme and matching Supabase redirect URLs.
- **Status:** open — assigned to mobile owners
- **Retest:** source read only.

### L-04 — `ios/MORTIOSV8/Config.swift` commits a publishable Supabase key

- **Severity:** Low
- **Component:** iOS v8 reference tree
- **Impact:** Publishable keys are client-side by design, but a committed production key complicates rotation.
- **Remediation:** Inject via xcconfig. Rotate if the key is retired.
- **Status:** open — assigned to iOS owners
- **Retest:** source read only.

### L-05 — Sensitive ad placement names drifted between Flutter and SQL

- **Severity:** Low
- **Component:** `get_ad_eligibility`
- **References:** Flutter uses `messages` / `proof_upload`; original SQL listed `chat` / `proof`
- **Impact:** A client bug could ask the server about a sensitive placement under a name the old RPC did not list. Flutter still blocks those names locally.
- **Remediation:** The replacement eligibility function now lists both name sets.
- **Status:** fixed in this repository
- **Retest:** contract test asserts `messages`, `proof_upload`, and `safety_ping`.

## Cross-platform authorization inconsistencies

| Topic | Flutter | Expo | mort-web | Production baseline |
|---|---|---|---|---|
| Guardian pause write | `set_teen_pause` | `set_teen_pause` | `mort_set_guardian_pause_v1` | `mort_set_guardian_pause_v1` |
| Guardian link table | `guardian_connections` | `guardian_connections` | `guardian_links` | `guardian_links` |
| Message send | `send_safe_message_v2` | legacy data helpers | production RPCs | `send_safe_message_v2` → `mort_send_message` |
| Teen rewarded ads | blocked in this PR | already blocked | not an ads client | eligibility RPC updated in this PR |
| Admin gate | Flutter route + RPCs | `useRequireRole("admin")` | `profiles.role === 'admin'` | staff roles in `private.user_roles` |
| `guardian_setup_status` | read-only in current Flutter profile writes | legacy | web migration still grants UPDATE | ACL dump still showed UPDATE on 2026-11-16 |

`mortapp/mort-workspace` is a static front-end prototype with demo data and no Supabase authorization path.

## What this audit does not claim

- It does not claim production is free of Critical or High issues. Live RLS, grants, Auth settings, and Edge Function gateway flags were not re-read from the hosted project.
- It does not claim ads, payments, identity verification, or push are production-enabled.
- It does not claim an independent penetration test.
- Verification intake being closed is a data-minimization control, not proof that adult identity is verified in production.
