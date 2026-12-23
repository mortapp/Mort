# MORT backend blockers

Date: 2026-12-23  
Production project: `jxbnrkasktbhtiujkhay`

These items need production access, owner credentials, or an explicit decision. They were not guessed.

## Access blockers

1. **Live production catalog was not inspected.** This environment has no `SUPABASE_DB_PASSWORD`, service-role key, or `SUPABASE_ACCESS_TOKEN`. Health checks reached `jxbnrkasktbhtiujkhay`, but schema, grants, advisors, and the migration ledger were not queried. The 2026-11-12 recovery dump and local replica were used instead.
2. **QA project `ckcxakhxqlkhppsxxjhv` was not used.** No QA database password or service-role key was available. `docs/QA_GUARDIAN_APPLICATION_API_TESTS.md` previously recorded that project as empty.
3. **Deleted project `rakjydmgwwgtdislanbt` was not contacted after the TLS failure.** It must stay unused.

## Production decisions

1. **Do not apply `20261223181000_backend_authorization_stabilization.sql` until an owner reviews it.** It is listed in `supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt`. Apply only through the established SQL-editor path, never `supabase db push`.
2. **Confirm every production admin has a `private.user_roles` grant before rebinding `public.is_admin()`.** The new helper ignores `profiles.role`. An admin who exists only as `profiles.role = 'admin'` would lose admin RLS.
3. **Confirm whether production already defines `private.is_eligible_guardian_of` and `private.teen_blocked_pending_guardian`.** The December guardian migration calls them, but they are absent from the committed recovery dump. The pending migration creates them only when missing.
4. **Do not revoke `authenticated` EXECUTE on `private.is_fully_consented_guardian`.** The live policy `guardian_reads_linked_teen_profiles` calls that function. Replica testing showed that revoking the grant hides profile rows, including a user's own profile read when policy evaluation fails.
5. **Pending production-baseline migrations already on `main` remain unapplied here:** onboarding/staff review boundaries, password attestation, and the job execution verification gate. Password attestation also needs the Vault secret and `password-guard` deployment.

## External gates

- Stripe live mode stays off until written Stripe and counsel approval for under-18 recipients.
- Identity-document intake stays closed while `verification_intake_approved` is false.
- Support chat stays closed until staffing and `SUPPORT_SCHEMA_READY` are authorized.
- Hosted Auth settings, leaked-password dashboard toggle, backups/PITR, and Sentry need owner dashboard access.
- Unmerged PR #149 contains later production work that is not on `main`. Reconcile that branch before treating `main` as the full production source.

## Residual engineering items

- `google-play-rtdn` still relies on `MORT_GOOGLE_PLAY_RTDN_SECRET`. Google Pub/Sub OIDC verification is not implemented.
- `qa-under-13-block.mjs` and `qa-ugc-report-block.mjs` hard-code the production URL and were not run locally.
- Production performance advisors were not rerun.
