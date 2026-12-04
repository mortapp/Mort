# Internal blocker status — 3 December 2026

| Item | Source state | Production |
|---|---|---|
| Guardian optionality, legacy consent revoke, unlink pause, Safety Ping redaction | Migrations `20261203142405` and `20261203143819` are on `main`. Do not replay them. | Already applied before those commits merged. Still needs independent review and a hosted current-schema regression. |
| Staff role `blocked_until` | `20261203150000_harden_staff_role_active_status.sql` on `main` (`1483b82`). | Applied in the SQL editor on 3 December 2026. The run returned success. It added nullable `public.profiles.blocked_until`, replaced `private.has_staff_role`, and recorded version `20261203150000`. Existing rows stay unblocked because the column is null. |
| Password guard | Client, QA, and `supabase/production-baseline-migrations/20261116130000_server_enforced_password_attestation.sql` are on `main` (`84fc64e`). The migration is not in the normal migrations folder. | Not applied. Do not apply until the shipped apps call password-guard and the Vault secret exists. Native leaked-password protection is still a separate Auth setting. |
| Account deletion lifecycle | Processor migrations are already on `main`. | Do not run a production deletion. A populated QA drill is still required. |
| Stripe | Architecture is documented. Controls stay disabled. | Do not enable live mode. |
| Backups | [Issue #57](https://github.com/mortapp/Mort/issues/57) open. | Protected credentials, artifact checksum, isolated restore. Never restore over production. |
| Android / iOS | Real-device and signed-store evidence missing. | BrowserStack capacity, a new signed AAB (do not touch the owner AAB), signed IPA, TestFlight. |

External gates that code cannot close: counsel approval of the teen task matrix, Stripe's written under-18 decision, moderator staffing, Apple and Google review.
