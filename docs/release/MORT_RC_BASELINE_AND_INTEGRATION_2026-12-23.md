# MORT release-candidate baseline and integration — 2026-12-23

This is an engineering delivery record for the isolated candidate branch `cursor/release-candidate-2026-12-ffd0`. It is not a production go-live authorization.

Statuses used below: **VERIFIED COMPLETE**, **IMPLEMENTED BUT UNVERIFIED**, **INCOMPLETE**, **BLOCKED BY EXTERNAL APPROVAL**, **NOT APPLICABLE**.

## Verdict

MORT is **not** 100% production-ready on 2026-12-23.

| Readiness lane | Status | Why |
|---|---|---|
| Engineering candidate | IMPLEMENTED BUT UNVERIFIED | Candidate branch exists and local source/SQL checks ran; GitHub CI on this new head has not finished in this record |
| Legal | BLOCKED BY EXTERNAL APPROVAL | Counsel approval, one terms set, and guardian-consent product rule remain owner/legal decisions |
| Payments | BLOCKED BY EXTERNAL APPROVAL | Guardian-owned Connect stays off; production schema and written Stripe/adult authorization are outstanding |
| Operations | BLOCKED BY EXTERNAL APPROVAL | Staffing, backup key, device testing, signing, monitoring DSN |
| Overall launch | INCOMPLETE | Client/production contract still has a large applied-source gap; live catalog was not queried |

## Release-candidate line

The coherent candidate is **PR #149** (`ops/production-readiness-2026-12-12` @ `2e536db2789abd775a5d6dff9b7c40c69c448425`).

- It contains PR #148 (`23747baeca55f99c8c705120dffa35124b772b2e`) and current `main` (`b55d199fe671b9139565ea23bbdd6f62dc43b7fd`).
- `git merge-tree` of #149 onto `main` is clean.
- PR #148 itself is still dirty against `main` (add/add conflict in `supabase/migrations/20261205045000_support_authorize_fail_closed.sql`).
- This run did **not** push to, rebase, or modify #148–#152 or `main`.

PR #150 and PR #151 were merged onto the candidate. PR #152 was reviewed and only the safe subset was ported. Its relocation of `20261204003000_close_verification_intake_until_second_approval.sql` out of the generic chain was **not** taken: the ops candidate already replays that file, and moving it would change a working chain.

## Baseline per PR (verified 2026-12-23 afternoon UTC)

| PR | Head SHA | Base | Mergeable | CI now | Notes |
|---|---|---|---|---|---|
| [#148](https://github.com/mortapp/Mort/pull/148) | `23747baeca55f99c8c705120dffa35124b772b2e` | `main` (stale base SHA `97cebf85`) | dirty / conflicts | [run 48985853455](https://github.com/mortapp/Mort/actions/runs/48985853455): backup-restore, DR, replica, stripe-security-freeze failed; stripe-local skipped | Draft. 782 commits ahead, 2 behind `main` |
| [#149](https://github.com/mortapp/Mort/pull/149) | `2e536db2789abd775a5d6dff9b7c40c69c448425` | #148 branch | mergeable, unstable | [run 49905191947](https://github.com/mortapp/Mort/actions/runs/49905191947): **stripe-local-regression failed** | Contains #148 + `main`. Failure: `qa-support-evidence-lifecycle.mjs` authorized preview non-2xx |
| [#150](https://github.com/mortapp/Mort/pull/150) | `ee059254e4f39d25d4f697a6c2c79635bdfd87e9` | `main` | clean | [run 51387006950](https://github.com/mortapp/Mort/actions/runs/51387006950): stripe-local and android-prod failed | Replay dies at `20261203142405` because `private.is_eligible_guardian_of` is missing. Android prod failed on Maven 429 |
| [#151](https://github.com/mortapp/Mort/pull/151) | `b3e62ad197ca5065556397eb291e86e4310d6be0` | `main` | clean | [run 51386787277](https://github.com/mortapp/Mort/actions/runs/51386787277): same two failures as #150 | Flutter jobs passed |
| [#152](https://github.com/mortapp/Mort/pull/152) | `dc6d57b02da31150c2900704d0bfb7b9851a6c26` | `main` | clean | [run 51389306919](https://github.com/mortapp/Mort/actions/runs/51389306919): stripe-local failed; android-prod later **succeeded** | Generic replay got past the guardian helper, then `team_hustle_location_notes_privacy` failed: `team_hustles.review_status` does not exist on the generic chain |
| mort-web [#48](https://github.com/mortapp/mort-web/pull/48) | `47d927721bd0e3901255b62cdeb9984065b463a2` | web `main` `9ecc324` | draft | [validate 49382199809](https://github.com/mortapp/mort-web/actions/runs/49382199809) success | Not merged here. A web `main` push deploys production |
| mort-web [#49](https://github.com/mortapp/mort-web/pull/49) | `3e87f72512fd0e751a80c4695b185378a24faece` | web `main` | open | [validate 51387372130](https://github.com/mortapp/mort-web/actions/runs/51387372130) success | Head moved since the morning review (`6c15265` → `3e87f72`). Authenticated dashboard QA still outstanding |

`main` last MORT CI on `b55d199` is [run 47480948096](https://github.com/mortapp/Mort/actions/runs/47480948096) from Dec 5; stripe-local was skipped. That historical green run is not proof of current functionality.

## #152 migration-chain review

Confirmed from current GitHub logs and source:

1. **`main` generic chain cannot replay.** PRs based on `main` fail `stripe-local-regression` at `20261203142405_guardian_optionality_unlink_legacy_consent.sql` with `private.is_eligible_guardian_of(uuid, uuid) does not exist`.
2. **The ops/#149 candidate already repaired that generic-chain hole** with `supabase/migrations/20261203160000_guardian_eligibility_helper_source.sql`. Production-baseline already records `20261203142300_restore_guardian_eligibility_helper_source_parity.sql` as applied.
3. **#152 relocated three production-only files** out of `supabase/migrations`. Two of those (`20261203142405`, `20261203143819`) are already absent from the ops generic chain. The third, `20261204003000`, is still on the ops generic chain and is applied on production. Relocating it on this candidate was rejected.
4. **#152 CI still failed** after its relocation, on the production-baseline team-hustle privacy test expecting `review_status`. That test change was not ported.
5. **#152 `feature-qa-helpers.mjs` removed QA cleanup** of `safety_reports` and QA jobs. That regression was not ported.
6. Useful #152 changes that were ported: staff-role `is_admin()`, teen 13–17 marketplace identity check, generic team-hustle RLS, JWT config entries, `send-push` bearer check, document-vault body limit, pending production authorization migration, admin `private.user_roles` fixtures.

Production-baseline safety: no destructive migration was added. New production files are listed only in `PENDING_PRODUCTION_APPROVAL.txt`. Nothing was applied to `jxbnrkasktbhtiujkhay`.

## Client/backend contract gap

**Cause:** Flutter was built against the generic `supabase/migrations` catalog. Production is a different catalog (2026-11-12 dump + applied production-baseline files). This is not a Flutter packaging bug.

Source comparison on this candidate, applied production files only, name existence only:

- Flutter RPCs referenced: 208; missing from applied production source: **119**
- Flutter tables/views referenced: 38; missing: **19**
- `user_blocks` exists on production; `blocks` does not
- `unblock_user_v2` exists; `unblock_user` does not
- `update_my_profile` does not exist on the applied production source
- Live catalog was **not** queried

Fixes landed on this candidate:

- Flutter now prefers `unblock_user_v2` and `user_blocks`, with generic fallbacks
- Pending production SQL adds `unblock_user` as a wrapper and a production-shaped `update_my_profile` that writes only recovered production profile columns
- PR #151 staff queues now read `safety_reports` and `verification_cases`

The remaining 100+ missing RPCs (push registration, guardian pause, onboarding writers, staff moderation, payments, ads, safety circle, and others) are **INCOMPLETE**. Porting them requires live catalog confirmation and per-object review. They were not bulk-copied from the generic chain.

## CI repairs on this candidate

| Failure | Cause verified | Repair |
|---|---|---|
| #149 `stripe-local-regression` | `support-evidence-url` returns 503 unless `SUPPORT_SCHEMA_READY=true`. Local generic chain has the support schema; CI did not set the flag | Isolated local CI now sets `SUPPORT_SCHEMA_READY=true`. Production remains unset |
| #150/#151 `stripe-local-regression` | `main` missing guardian helper | Candidate uses the ops chain, which already defines the helper |
| #150/#151 android-prod APK | Maven Central HTTP 429 | Candidate already has Gradle retry/backoff. #152 later android-prod **succeeded**, confirming the 429 was transient |
| #152 stripe-local | privacy test expected `review_status` on generic `team_hustles` | Not reproduced on this candidate; #152 test rewrite was not taken |

Skipped hosted Stripe jobs are **not** counted as passing.

## What this run changed

Branch: `cursor/release-candidate-2026-12-ffd0`  
Base commit: `2e536db2789abd775a5d6dff9b7c40c69c448425` (PR #149)

Commits on this candidate after `2e536db2`:

- `20910d4e` merge PR #150
- `a8f33f95` merge PR #151
- candidate repair commit: pending-production SQL, client compatibility, local CI support flag, and this report

Changed files in the repair commit:

- `docs/release/MORT_RC_BASELINE_AND_INTEGRATION_2026-12-23.md`
- `flutter_mort/lib/data/repositories/safety_repository.dart`
- `scripts/create-local-test-users.mjs`
- `scripts/feature-qa-helpers.mjs`
- `scripts/qa/backend-authorization-stabilization.test.mjs`
- `scripts/qa/client-production-contract.mjs`
- `scripts/stripe-local-ci.mjs`
- `scripts/stripe-local-ci.test.mjs`
- `supabase/config.toml`
- `supabase/functions/document-vault-access/index.ts`
- `supabase/functions/send-push/index.ts`
- `supabase/migrations/20261223180000_backend_authorization_stabilization.sql`
- `supabase/production-baseline-migrations/20261223160000_teen_ads_profile_and_ping_guards.sql`
- `supabase/production-baseline-migrations/20261223181000_backend_authorization_stabilization.sql`
- `supabase/production-baseline-migrations/20261223182000_production_client_contract_compat.sql`
- `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt`
- `supabase/production-baseline-migrations/README.md`
- `supabase/production-baseline-tests/backend_authorization_stabilization.test.sql`

## Tests actually run in this environment

| Command / procedure | Result |
|---|---|
| `node --test` security, guardian, user-blocks, stripe-local-ci, backend-authorization source tests | 38 passed, 0 failed, 0 skipped |
| `node scripts/qa/client-production-contract.mjs` | Applied-only gap: 119 RPCs, 19 tables |
| Production dump + Nov 13–15 ledger + ACL/config/auth triggers + applied + pending SQL on local `supabase/postgres:17.11` | **Replay completed**, including `20261223160000`, `20261223181000`, `20261223182000`. After replay: `public.unblock_user`, `public.unblock_user_v2`, `public.update_my_profile`, `private.is_eligible_guardian_of` exist. `public.is_admin()` is absent on this production catalog, so the pending rebind correctly no-ops |
| Generic `supabase/migrations` replay on a second local Postgres | **Partial**: 48 files applied, then stopped at `storage.allow_any_operation` because this VM could not complete `supabase start` (`DbSetupError` / Realtime repo connection during image init) |
| `supabase start` for the production replica | Failed in this VM; SQL was applied directly to Postgres instead |
| Flutter analyze/test, Deno Edge tests, full `stripe-local-ci.mjs`, device tests | Not run here: Flutter/Deno were not installed; GitHub CI on the new head is the remaining verification |

Local production replay used documented stubs because the standalone image lacked a fully migrated Auth/Storage catalog: `storage.objects`/`buckets`, `storage.foldername`, `auth.email_confirmed_at`, `auth.identities`, `auth.sessions`, `auth.mfa_factors`, `auth.uid`/`role`/`jwt`. Storage policies were applied after the stub. This is not a substitute for the official replica fingerprint job.

## Remaining work by status

| Item | Status |
|---|---|
| Isolated candidate branch from #149, with #150 and #151 merged | IMPLEMENTED BUT UNVERIFIED until this head's CI finishes |
| Local CI `SUPPORT_SCHEMA_READY` for support-evidence preview | IMPLEMENTED BUT UNVERIFIED on GitHub CI |
| Flutter unblock / block-list production names | IMPLEMENTED BUT UNVERIFIED on a device or live API |
| Pending `update_my_profile` / `unblock_user` production SQL | IMPLEMENTED BUT UNVERIFIED; owner must approve before any production apply |
| #150 teen-ad/profile/Safety Ping migration on production | IMPLEMENTED BUT UNVERIFIED; pending approval, not applied |
| Remaining Flutter RPCs/tables absent from applied production source | INCOMPLETE |
| Guardian-owned Stripe Connect on production | BLOCKED BY EXTERNAL APPROVAL |
| Live production catalog, RLS, grants | BLOCKED BY EXTERNAL APPROVAL (no DB credentials) |
| Device, signing, store submission | BLOCKED BY EXTERNAL APPROVAL |
| Counsel, terms, staffing, backup key, Sentry DSN | BLOCKED BY EXTERNAL APPROVAL |
| Changing the 13–17 age range | NOT APPLICABLE; not changed |
| Production deploy, live payments, app-store release | NOT APPLICABLE; not performed |

## Owner blockers

1. Read-only production database access to confirm the live catalog against the source gap list.
2. Approval before applying any pending production-baseline file.
3. Confirm every production admin has a `private.user_roles` grant before any future `is_admin()` rebind. Production currently has no `public.is_admin()` in the replayed catalog.
4. Create `MORT_BACKUP_ENCRYPTION_KEY` before any merge of the #148/#149 backup-envelope change to `main`.
5. Device testing, signing credentials, BrowserStack quota.
6. Legal decisions: one terms set, guardian-consent enforcement, counsel approval.
7. Keep payments disabled until written Stripe and adult-account authorization.
8. Do not merge mort-web to `main` without an explicit production deploy decision.

## Explicit subsystem statement

This integration candidate is a working engineering branch, not a production release. It does **not** meet production requirements. No production system was changed.
