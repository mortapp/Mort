# Internal blocker status — 3 December 2026

| Item | Source state | Production |
|---|---|---|
| Staff role `blocked_until` | `20261203150000` on `main`. | Applied in the SQL editor. Recorded as version `20261203150000`. |
| Verification intake | `20261204003000_close_verification_intake_until_second_approval.sql` on `main`. Adds `verification_intake_approved` default false, a case-insert trigger, and a restrictive Storage policy. It does not rewrite live status functions. | Not applied until the SQL editor run below succeeds. `real_document_collection` stays unchanged. |
| Support | Website [PR #48](https://github.com/mortapp/mort-web/pull/48) removes queries against the missing `support_tickets` table. Edge Function `SUPPORT_SCHEMA_READY` exists only on integration branch. | Do not create `support_internal_authorize()` by itself. That would let deployed functions pass the missing-RPC failure and then hit the missing tables. Do not deploy support functions until the canonical schema exists. |
| PR #148 parity | Draft, 400+ commits. Exact-head CI was still running. One replica function-name mismatch is still unidentified. | Not merged. Do not invent a function or edit the expected fingerprint to force a pass. |
| Password guard | Source and baseline migration are on `main`. | Not applied. |
| Stripe | Controls inspected disabled. | Leave them false. |
| Backups, legal, mobile | Still external. | No restore, no store submission, no live payments. |

External gates that code cannot close: counsel approval, Stripe's written under-18 decision, moderator staffing, Apple and Google review, a proven backup restore.
