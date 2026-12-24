# MORT Pass 3 operations runbook

Status: engineering procedure only. This document does not authorize production
changes, live payments, support enablement, or secret creation.

## Monitoring and alerting

1. Watch GitHub Actions `MORT CI` on the release branch. A cancelled or skipped
   job is not a pass.
2. Watch Edge Function error rates for `stripe-webhook`, `stripe-reconcile-ledger`,
   `send-push`, and support functions after an authorized deploy.
3. Watch `private.stripe_reconciliation_runs` for `needs_review` or `failed`.
4. Watch stuck webhook leases with `stripe_server_detect_stuck_webhook_leases_v1`.
5. Page a named on-call owner only after staffing is assigned. Until then,
   monitoring remains owner-operated.

## Incident response

Follow `docs/operations/MORT_INCIDENT_RESPONSE_PLAN.md`.

1. Record UTC time, release, and a redacted correlation ID.
2. Protect people first.
3. Close the smallest affected capability.
4. Preserve audit rows. Do not paste message, location, ID, proof, or token
   content into normal channels.
5. Require two-person review for high-impact payment or safety actions.

## Negative-balance escalation

1. A transfer reversal that cannot be recovered writes
   `private.stripe_negative_balance_reviews`.
2. Treat the row as `needs_review`. Do not retry a real-money movement from this
   branch.
3. Two operators compare the local ledger, the provider object, and the
   financial audit event before any later authorized recovery.
4. Live Stripe remains disabled until written provider and owner approval.

## Support staffing gate

1. Leave production `SUPPORT_SCHEMA_READY` unset.
2. Do not set `SUPPORT_SCHEMA_READY=true` until named support staff, hours, and
   escalation contacts are assigned by the owner.
3. Support pages must keep failing closed to the published support email while
   the flag is unset.

## `MORT_BACKUP_ENCRYPTION_KEY` configuration

Do not invent, commit, print, or paste a key into chat, tickets, or source.

1. An owner generates a 32-byte key offline and stores it only in the approved
   secret manager.
2. The value is base64 for exactly 32 bytes, matching
   `scripts/encrypt-backup-archive.mjs`.
3. CI and operators read the key from the environment variable
   `MORT_BACKUP_ENCRYPTION_KEY`.
4. Backup jobs fail closed when the variable is absent.
5. Rotation requires a new key, a new encrypted archive, and a restore drill
   before the old key is retired.
6. Merging backup-envelope changes to `main` stays blocked until the owner
   confirms the secret exists in the protected environment.
