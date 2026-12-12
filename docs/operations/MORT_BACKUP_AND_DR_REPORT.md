# MORT Backup And Disaster-Recovery Report

Updated: 12 December 2026

## Current evidence (12 December 2026)

| Item | Current evidence |
|---|---|
| Authoritative project | `jxbnrkasktbhtiujkhay` (Supabase Free plan: **no** platform-managed daily backups or PITR) |
| Applied migrations | 157 ledger rows; manifest reconciled |
| Current verified encrypted production artifact | **Yes**: `MORT Encrypted Backup` run [48991303885](https://github.com/mortapp/Mort/actions/runs/48991303885) on `main`, 2026-12-12 15:25Z. Schema snapshot (100 relations, 113 policies, 263 functions, 157 migrations) plus feature data (58 tables, 190 rows, plaintext SHA-256 `6F0C45C61AB68450D1212D0260C5E089718CC5E02EB15FEBC5775A973692BFCD`). Ciphertext SHA-256 `6fc323fb…d8b0`. Artifact `mort-encrypted-backup` is retained until 2027-01-11. |
| Production restore drill | **PASS**: `MORT Production Backup Restore Drill` run [48992111885](https://github.com/mortapp/Mort/actions/runs/48992111885) |
| Synthetic full DR drill (auth + private + public + Storage bytes) | CI job `disaster-recovery-drill` (local replicas) |
| Weekly schedule | `17 7 * * 1` on `main`, succeeding |

### Production restore drill result

`.github/workflows/mort-production-restore-drill.yml` together with
`scripts/dr/restore-production-feature-backup.mjs`:

1. Downloaded the real encrypted artifact from run 48991303885.
2. Verified the ciphertext checksum (expected = actual).
3. Confirmed that a wrong passphrase cannot decrypt it.
4. Decrypted it with `BACKUP_ARCHIVE_PASSPHRASE` and confirmed the plaintext SHA-256 matches the value logged at backup time.
5. Built an empty, disposable local replica of production (baseline plus ledger replay, `BUILD_ONLY=1`).
6. Restored all 58 tables and 190 rows (about 100 ms), with fingerprints computed per table and per row:
   - **0 mismatches**
   - **0 column drift**
   - **0 orphaned public/Storage foreign keys**
7. Destroyed the plaintext and the replica. Only a counts-and-hashes report was uploaded.

The drill never connects to a hosted database as a restore target.

Findings:
- **Out of scope for this backup:** `auth.users` rows. These are referenced by `profiles` (13), `job_status_events` (8) and `application_status_events` (2). Private Storage object **bytes** are also out of scope. A public-only restore therefore leaves those references dangling until auth is restored. The full DR path (`scripts/dr/dr-full-backup.mjs`, `DR_SOURCE=production`) captures auth and Storage bytes. However, it needs `SUPABASE_SERVICE_ROLE_KEY` in `backend-operations`, which is not configured yet (owner action).
- **Backup format caveat:** the feature-data writer serializes rows through node-pg, so numerics lose trailing scale (for example `25.00` becomes `25`), and integers above 2^53 would lose precision. Current money columns are `numeric(10,2)`, so values round-trip exactly; the drill compares through the column types. Long term, the writer should emit `to_jsonb(row)::text` verbatim.
- **RTO for the public-data restore:** under 15 minutes end to end on a CI runner. Replica build is the dominant cost; the data load itself takes about 0.1 s.
- **RPO:** 7 days (weekly schedule) on the Free plan. A Pro plan adds daily platform backups, and PITR reduces RPO to minutes.

---

## Historical status (3 December 2026, superseded)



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

