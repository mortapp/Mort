# MORT backend audit

Date: 2026-12-23  
Branch: `cursor/backend-stabilize-e0ba`  
Production project: `jxbnrkasktbhtiujkhay`  
Deleted project (not used): `rakjydmgwwgtdislanbt`

This is an update of the backend findings after the follow-up implementation pass. Earlier markdown was treated as a claim, not as current proof.

## Scope

Database, migrations, RLS, Auth-facing RPCs, Edge Functions, storage policies, and backend QA scripts. Flutter and public-site changes were reviewed only where they overlap this branch.

## Live access

| Target | Result |
|---|---|
| `jxbnrkasktbhtiujkhay` | Health endpoint reachable. No database password, service-role key, or access token in this environment. Live catalog was not queried. |
| `rakjydmgwwgtdislanbt` | Not contacted. |

Schema comparison used the committed recovery dump, the 2026-11-16 ACL snapshot, the local generic chain, and a freshly rebuilt production replica.

## Confirmed defects addressed on this branch

1. **Generic chain could not replay.** `main` still places three production-only December migrations in `supabase/migrations`. Local and CI replay fail with `private.is_eligible_guardian_of(uuid, uuid) does not exist`. PR #150 and PR #151 `stripe-local-regression` failed for that reason.
2. **`public.is_admin()` trusted `profiles.role`.** Staff authority belongs in `private.user_roles` with an active, unblocked profile.
3. **Generic `team_hustles` tables had no RLS.**
4. **Marketplace identity did not re-check teen ages 13-17.**
5. **Edge Function JWT declarations were incomplete.**
6. **Client writes to date of birth and `guardian_setup_status`.** The generic chain granted table-level `UPDATE` on `profiles`. The 2026-11-16 production ACL still grants `UPDATE (guardian_setup_status)`.
7. **Teen rewarded ads and Spark grants.** Generic `grant_mort_spark_reward` issued grants without an adult check.
8. **`google-play-rtdn` authenticated only with a shared header.**
9. **Play-release QA helpers hard-coded the production URL**, so local age-gate scripts could not target localhost.

## CI failure on PR #152 head `dc6d57b`

`stripe-local-regression` failed because this branch changed `team_hustle_location_notes_privacy.test.sql` to insert `review_status`. The Issue #70 disposable baseline creates `team_hustles` without that column. The failure is caused by PR #152. It is not the `main` replay failure: PR #152 got past `supabase start` and then failed in the privacy fixture.

`main` push CI skips `stripe-local-regression`. PR #150 and PR #151 fail that job earlier, during `supabase start`, on the unrepaired generic chain.

## Cross-PR contradictions

| PR | Relationship to #152 |
|---|---|
| #148 draft, `integration/mort-single-master-pr-2026-12-03` | Conflicts with `main` (`mergeable: false`). Relocates two December files, but still keeps `20261204003000_close_verification_intake_until_second_approval.sql` in both `supabase/migrations` and `supabase/production-baseline-migrations`. Adds `20261203160000_guardian_eligibility_helper_source.sql` to the generic chain. Latest recorded CI run `48985853455` failed replica acceptance, backup restore, disaster recovery, and stripe-security-freeze. `stripe-local-regression` was skipped on that run. |
| #149 `ops/production-readiness-2026-12-12` | Targets the integration branch, not `main`. Latest CI `49905191947` failed `stripe-local-regression` in `qa-support-evidence-lifecycle.mjs`. Also still keeps `20261204003000` in the generic chain. Overlaps #152 on the relocated December files, pending-approval list, README, and QA helpers. |
| #150 security/teen-safety | Adds `20261223160000_teen_ads_profile_and_ping_guards.sql` and the same `verification-provider-event` JWT declaration. Database fixes were applied on the local replica in a rolled-back transaction: the migration succeeded, client `guardian_setup_status` writes were denied, and the trigger still denied the write after the column grant was restored. Spark and ad functions are absent on the production replica, so those PR #150 replacements were no-ops there. PR #150 CI failed `stripe-local-regression` because the generic chain on `main` cannot start. |
| #151 Flutter | No overlapping backend files with #152. CI failed `stripe-local-regression` on the `main` replay defect, and `android-prod-device-test-apk` on a Gradle network download. |

Merging #152 with #148, #149, or #150 requires a manual reconciliation of migration placement, `PENDING_PRODUCTION_APPROVAL.txt`, `README.md`, and `supabase/config.toml`.

## Residual risks

- Live production catalog was not readable.
- Pending production migrations, including the new eligibility guards, are not applied.
- Pub/Sub OIDC is enforced only after `MORT_GOOGLE_PLAY_RTDN_AUDIENCE` is configured.
- Stripe live mode, identity-document intake, and support chat remain gated.
- Hosted Auth dashboard settings were not verified.
