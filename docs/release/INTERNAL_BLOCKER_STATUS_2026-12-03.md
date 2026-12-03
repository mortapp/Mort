# Internal blocker status — 3 December 2026

Source-only update after the production-readiness re-audit. Nothing in this file was applied to the live database.

| Item | Source state | Still required before it counts as closed |
|---|---|---|
| Guardian optionality, legacy consent revoke, unlink pause, Safety Ping redaction | Migrations `20261203142405` and `20261203143819` are on `main` and were already applied in production before those PRs merged. Do not replay them. | Independent review and a hosted current-schema regression. Source contract test: `scripts/qa/guardian-dec3-contract.test.mjs`. |
| Staff role `blocked_until` | `20261203150000_harden_staff_role_active_status.sql` is on `main` (commit `fce1565`). [PR #124](https://github.com/mortapp/Mort/pull/124) is superseded and closed. | Hosted QA, then an authorized production apply. Live helper does not enforce this until that apply. |
| Password guard | Open [PR #133](https://github.com/mortapp/Mort/pull/133), based on an older `main`. Not rebased in this pass because it touches Auth triggers, Flutter, and iOS together. | Rebase onto current `main`, exact-head CI, client rollout before DB enforcement, Vault secret, owner-authorized deploy. Native leaked-password protection is still a separate Auth setting. |
| Account deletion lifecycle | Worker and scheduler exist in production. [PR #137](https://github.com/mortapp/Mort/pull/137) is open on an older base. Request table was empty at audit time. | Rebase, exact-head CI, populated QA drill (retention, Storage, Auth). No production deletion. |
| Stripe | Controls disabled. Architecture hold: `docs/architecture/STRIPE_CONNECT_HOLD_2026-12-03.md`. | Sandbox evidence and written provider/legal approval. Do not enable live mode. |
| Backups | [Issue #57](https://github.com/mortapp/Mort/issues/57) open. | Protected credentials, artifact checksum, isolated restore. Never restore over production. |
| Android / iOS | Real-device and signed-store evidence missing. | BrowserStack capacity, signed AAB (new artifact; do not touch the owner AAB), signed IPA, TestFlight. |

External gates that code cannot close: counsel approval of the teen task matrix, Stripe's written under-18 decision, moderator staffing, Apple and Google review.
