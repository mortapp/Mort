# MORT backend test results

Date: 2026-12-23  
Environment: local Docker Supabase. Production was not targeted.  
CLI: Supabase 2.109.0 for the generic chain; 2.122.1 for the production replica.

## Summary

| Suite | Pass | Fail | Notes |
|---|---:|---:|---|
| `node --test scripts/qa/backend-authorization-stabilization.test.mjs` | 5 | 0 | Relocation, staff-role binding, pending production file, JWT config, Edge Function guards |
| `node --test scripts/qa/guardian-dec3-contract.test.mjs scripts/qa/staff-role-active-status.test.mjs` | 13 | 0 | Relocated guardian contract still holds |
| `node scripts/qa-migration-file-encoding.mjs` | 250 migrations | 0 | UTF-8 without BOM |
| `deno test supabase/functions/_tests` | 30 | 0 | Password DOB, Stripe history/quote/status/webhook |
| `deno check` send-push and document-vault-access | 2 | 0 | |
| Generic `supabase db reset` | 1 | 0 | Applied through `20261223180000` |
| `scripts/qa-rls.mjs` | 1 suite | 0 | Cross-user profile, job, conversation, notification, storage, admin queue |
| `scripts/qa-smoke.mjs` | 1 suite | 0 | Local target |
| `scripts/qa-role-forgery.mjs` | 1 suite | 0 | |
| `scripts/qa-public-data-boundaries.mjs` | 1 suite | 0 | |
| `scripts/qa-job-applications.mjs` | 1 suite | 0 | |
| `scripts/qa-job-lifecycle.mjs` | 1 suite | 0 | |
| `scripts/qa-marketplace-state-machine.mjs` | 1 suite | 0 | |
| `scripts/qa-messaging-safety-state-machine.mjs` | 1 suite | 0 | |
| `scripts/qa-guardian-optional.mjs` | 1 suite | 0 | |
| `scripts/qa-saved-jobs.mjs` | 1 suite | 0 | |
| `scripts/qa-complete-multi-user-isolation.mjs` | 1 suite | 0 | After admin `user_roles` fixture |
| Production replica journeys | 53 | 0 | `scripts/qa/replica/journeys.mjs` |
| Production replica authz | 108 | 0 | `scripts/qa/replica/authz.mjs` |
| Production replica password | 45 | 0 | `scripts/qa/replica/password.mjs` |
| Baseline SQL tests | 6 | 0 | Includes new stabilization test and repaired team-hustle privacy test |
| `node scripts/qa-stripe-pre-provider-gate.mjs` | 1 | 0 | Source gate |

Counted automated checks above: **generic/local suites passed; replica 206/206 journey+authz+password assertions passed.**

## Evidence excerpts

Generic reset:

```
Applying migration 20261203150000_harden_staff_role_active_status.sql...
Applying migration 20261205045000_support_authorize_fail_closed.sql...
Applying migration 20261223180000_backend_authorization_stabilization.sql...
Finished supabase db reset on branch cursor/backend-stabilize-e0ba.
```

Anonymous profile read:

```
HTTP 401 {"code":"42501",...,"message":"permission denied for table profiles"}
```

Authenticated direct `team_hustles` SELECT:

```
ERROR: permission denied for table team_hustles
```

RLS QA:

```
[qa-rls] PASS: teen cannot update another teen profile
[qa-rls] PASS: guardian cannot access unrelated teen
[qa-rls] PASS: user cannot read another user's notifications
[qa-rls] RLS QA passed.
```

Replica:

```
parity: identical
journeys 53/53, authz 108/108
password: 45/45
```

Catalog after generic reset:

- `team_hustles.relrowsecurity = true`
- `team_hustle_members.relrowsecurity = true`
- no public tables with RLS disabled
- `public.is_admin()` body is `private.has_staff_role(array['admin']::public.mort_role[])`
- `anon` cannot execute `is_admin` or `get_public_trust_badges`

Performance sample on the empty local generic database:

```
select private.has_staff_role(array['admin']::public.mort_role[]);
Execution Time: 2.544 ms
```

This is a local empty-catalog timing, not a production load test.

## Not run

- Hosted production advisors and catalog dump: no database password or access token
- Hosted QA project tests: no QA credentials; docs record that project as previously empty
- `qa-under-13-block.mjs` and `qa-ugc-report-block.mjs`: helpers hard-require the production URL
- Full `scripts/run-mort-stripe-regression.ps1` Flutter/Stripe hosted path
- Live Stripe provider E2E
