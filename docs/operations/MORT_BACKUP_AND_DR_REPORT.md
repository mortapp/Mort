# MORT Backup And Disaster-Recovery Report

Updated: 12 December 2026 (evening)

## Recovery coverage at a glance

A database restore alone is not disaster recovery. Each layer has its own
backup, its own restore procedure and its own verification:

| Layer | Backed up | Restore procedure | Verified | Status |
|---|---|---|---|---|
| Public schema rows | `MORT Encrypted Backup` (weekly) and full DR drill | `restore-production-feature-backup.mjs`, `dr-full-restore.mjs` | Production drills 48992111885 and 49022605263 | **DONE** |
| Private schema (staff roles, safety, support internals: 34 tables) | Full DR drill | `dr-full-restore.mjs` step 5 | Run 49022605263: hashes match, `user_roles=3` | **DONE** |
| Login accounts and auth records (`auth.users`, `auth.identities`, MFA, passkeys, SSO, OAuth clients, audit log) | Full DR drill | `dr-full-restore.mjs` step 5 (auth first) | Run 49022605263: 13 users and 13 identities restored, byte-identical; GoTrue serves all 13; bcrypt hashes intact (11 password plus 2 Google-only); a restored production account signs in and reads only its own profile under RLS | **DONE** |
| Auth project configuration (Google OAuth client, redirect URLs, SMTP/Resend, rate limits, password policy) | Not data; not in any backup | "Auth configuration recovery" below | Inventory captured 12 Dec | **OWNER**: keep the Google client secret and SMTP key in the key manager |
| Storage buckets and object metadata (8 buckets, 9 objects) | Full DR drill | `dr-full-restore.mjs` steps 3 and 5 | Run 49022605263 | **DONE** |
| Storage object bytes (9 objects, 126 bytes total today) | Only once `SUPABASE_SERVICE_ROLE_KEY` is in `backend-operations` | `dr-full-restore.mjs` step 4 (upload) and verification (sha256 per object) | Full-byte mode proven on local replicas (CI `disaster-recovery-drill`, local run 12 Dec: 3/3 objects identical); not yet run against production | **OWNER**: add the secret, and the weekly drill switches to full mode automatically |
| Vault secrets, Edge Function secrets | Not portable (bound to the source root key) | Recreate from the key manager | Names inventoried from `Deno.env.get` in `supabase/functions` (Stripe `STRIPE_*`/`MORT_STRIPE_*`, `MORT_PASSWORD_ATTESTATION_SECRET`, `SEND_PUSH_INVOKE_SECRET`, `FCM_*`, `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`, `MORT_GOOGLE_PLAY_RTDN_SECRET`, `REVENUECAT_WEBHOOK_AUTH_HEADER`, `IDENTITY_VERIFICATION_*`, `ANTHROPIC_API_KEY`/`OPENAI_API_KEY`, `SUPPORT_*`, `MORT_PUBLIC_API_KEY`); values must live in the key manager | **OWNER** |
| Edge Function code | Git | `supabase functions deploy` from the tagged commit | CI | DONE |

### Production full DR drill (12 December 2026)

Workflow `.github/workflows/mort-production-full-dr-drill.yml` ran as
[run 49022605263](https://github.com/mortapp/Mort/actions/runs/49022605263),
weekly `41 7 * * 1` once on `main`. Steps:

1. Read-only `repeatable read` snapshot of production via the pooler, using `SUPABASE_DB_PASSWORD`: 120 tables, 304 rows, 13 auth users, 34 private tables, a 9-object Storage manifest.
2. Sealed in the AES-256-GCM envelope, bound to `jxbnrkasktbhtiujkhay`/`full-dr-v1`. Uploaded as `mort-full-dr-backup` (30 days). The key is `MORT_BACKUP_ENCRYPTION_KEY` when configured; otherwise it is base64(sha256("mort-full-dr-v1:" + `BACKUP_ARCHIVE_PASSPHRASE`)).
3. Built an empty disposable production replica on the runner and restored into it (never a hosted project).
4. Verification, all PASS: schema compatibility; per-table content hashes (120/120); auth users and identities; private schema; 13 sequences; 0 orphaned foreign keys across 227 constraints; the GoTrue admin API returns every restored user with the same email; bcrypt hashes intact; a restored production account signs in with a password set directly as a bcrypt hash in `auth.users` (proving GoTrue verifies database-supplied hashes, which is how the original passwords keep working) and reads only its own profile under RLS.
5. Accepted drift: production GoTrue is newer than the replica's, so `auth.custom_oauth_providers` and `auth.saml_providers` have extra columns. Both tables are empty in production. The restore accepts column drift only for tables with zero backed-up rows and reports it; any drift on a table with rows fails the drill.
6. Total restore time: about 0.8 s for data; RTO is dominated by building the replica (about 3 min).

The two Google-only accounts need the Google provider configured on the recovered project, or they cannot sign in (see below).

### Auth configuration recovery (not data)

Current production auth settings (public `/auth/v1/settings`, 12 Dec): email
and Google providers enabled, signup open, email confirmation required
(`mailer_autoconfirm=false`), SAML off, passkeys off. On a recovered project:

1. Re-enter the Google OAuth client ID and secret from the key manager, and add the new project's callback URL in Google Cloud Console.
2. Set Site URL `https://mortapp.org` and the redirect allow-list (copy it from the production dashboard into the key manager now).
3. Configure custom SMTP (Resend) with sender `mortapp.org`. DNS is already verified (DKIM `resend._domainkey`, return-path `send.mortapp.org`).
4. Recreate the Vault secret `mort_password_attestation_secret` and the Edge Function secrets, then redeploy `password-guard`.
5. Verify: email signup, confirmation email, password sign-in for a restored account, Google sign-in for a restored Google account.

### Storage bytes procedure (owner action to complete)

1. Add `SUPABASE_SERVICE_ROLE_KEY` (production) to the `backend-operations` environment, with a required reviewer.
2. Run the "MORT Production Full DR Drill" workflow. It switches to `DR_STORAGE_BYTES=full`, downloads every object, checks its size against the metadata, records sha256, restores through the Storage API, and re-downloads to compare hashes.
3. Expected result today: 9/9 objects identical (126 bytes; the content is synthetic evidence files).

## Earlier evidence (12 December 2026, public-data drill)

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
- **Out of scope for this backup:** `auth.users` rows. These are referenced by `profiles` (13), `job_status_events` (8) and `application_status_events` (2). Private Storage object **bytes** are also out of scope. A public-only restore therefore leaves those references dangling until auth is restored. The full DR path (`scripts/dr/dr-full-backup.mjs`, `DR_SOURCE=production`) captures auth and Storage bytes. Auth is now covered by the production full DR drill (run 49022605263); only Storage bytes still need `SUPABASE_SERVICE_ROLE_KEY`.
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

