# MORT Backup And Disaster-Recovery Report

Updated: 3 December 2026

## Verified production target

| Item | Current evidence |
|---|---|
| Authoritative project | `jxbnrkasktbhtiujkhay` |
| Database | PostgreSQL 17.11 |
| Applied migrations | 137; latest `20261203143819` |
| Private Storage buckets | Six |
| Current verified encrypted production artifact | **None found** |
| Isolated restore drill | **Not performed** |
| Production data/object recovery | **Not certified** |

The previously documented 2 August 2026 snapshot belongs to the deleted project
`rakjydmgwwgtdislanbt`. It is historical evidence only and is not a backup of
the authoritative production project. Do not restore it or use it as evidence
of current production recoverability.

## Workflow boundary

`.github/workflows/mort-backup-metadata.yml` is intended to run in the
protected `backend-operations` GitHub environment.

- Scheduled runs create a metadata-only schema snapshot; they do not export
  user table rows.
- Feature-data export is manual opt-in only. It captures all rows from public
  tables plus Storage object metadata and is sensitive. It does not capture the
  bytes of the six private Storage buckets and is therefore not a complete
  application-data backup.
- Archives are encrypted with the repository's authenticated AES-256-GCM
  envelope helper using `MORT_BACKUP_ENCRYPTION_KEY`. The archive helper has a
  512 MiB plaintext size ceiling and fails closed above that limit.
- `scripts/decrypt-backup-archive.mjs` verifies the encrypted checksum and GCM
  authentication, binds decryption to the production project/kind, and writes
  the plaintext archive with owner-only permissions. Run it only on an isolated
  operator-controlled host; it does not restore into any Supabase project.
- The workflow requires `SUPABASE_DB_PASSWORD` and
  `MORT_BACKUP_ENCRYPTION_KEY` in the protected environment, plus at least one
  required environment reviewer.
- Plaintext archive files are removed from the runner workspace after upload.

The workflow code does not prove that the environment secrets exist, that the
environment has reviewer protection, or that a scheduled/manual run succeeded.
Those are separate operator checks.

## Recovery status

**HOLD — no current production backup artifact or restore evidence is verified.**

Before real users are admitted:
1. Configure and verify the production DB credential in the protected
   `backend-operations` environment without exposing its value.
2. Generate a fresh random 32-byte encryption key, store it only as
   `MORT_BACKUP_ENCRYPTION_KEY` in the approved secret manager, and document
   independent recovery custody. Never put the key in Git, chat, or logs.
3. Require an environment reviewer and confirm artifact retention/offsite
   policy.
4. Run a metadata-only production backup first; verify the encrypted artifact
   checksum and decrypt it in an isolated operator-controlled environment.
5. Define a complete data and Storage-object backup strategy; the optional
   feature-data exporter alone is not a full backup.
6. Restore into an isolated nonproduction project, verify schema/migration
   parity, role/RLS behavior, object integrity, and application smoke tests.
7. Record RPO/RTO owners and obtain sign-off from the release owner.

Do not run a destructive restore against production. The old deleted-project
snapshot is not a recovery point for the current project.

## Recovery objectives

The following remain proposed, not contractually staffed:

| Scope | RPO | RTO |
|---|---:|---:|
| Schema/migrations/functions | 24 hours | 4 hours |
| Critical configuration metadata | 24 hours | 4 hours |
| User data | Not established | Not established |
| Storage objects | Not established | Not established |

