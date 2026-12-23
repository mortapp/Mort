# STRIPE_TEST_RESULTS.md

**Date:** 2026-12-23  
**Environment:** local Cloud Agent VM. Test mode / local PostgreSQL only.  
**Skipped tests counted as passing:** no

## Commands and real results

### 1. Deno Edge Function unit tests

```bash
deno test --no-config --lock=deno.lock --frozen --node-modules-dir=none --allow-read --allow-env supabase/functions/_tests
```

Result:

```
ok | 115 passed | 0 failed (2s)
```

Includes the original suite plus new coverage for restricted keys, pinned API version, full/partial reversals, dispute fund movement, deauthorization, reconciliation discrepancy, and stuck-lease classification.

`stripe_payment_state_test.ts` reports `running 0 tests` and `stripe_payment_state_test: PASS` as a self-check script, matching prior suite behavior. It is not counted as a skipped hosted test.

### 2. Deno type-check of changed Stripe entrypoints

```bash
deno check --no-config --lock=deno.lock --frozen --node-modules-dir=none \
  supabase/functions/_shared/stripe.ts \
  supabase/functions/stripe-webhook/index.ts \
  supabase/functions/stripe-create-transfer-reversal/index.ts \
  supabase/functions/stripe-reconcile-ledger/index.ts \
  supabase/functions/stripe-create-job-payment-intent/index.ts
```

Result: all five entrypoints checked with no errors.

### 3. Guardian Connect contract / migration-structure Node tests

```bash
node --test scripts/qa/stripe-guardian-connect-migration-structure.test.mjs \
  scripts/qa/stripe-guardian-owned-connect-contract.test.mjs
```

Result:

```
# tests 17
# pass 17
# fail 0
# skipped 0
```

### 4. Production-baseline SQL dry-run / adversarial replay

```bash
node scripts/qa/run-stripe-production-baseline-sql.mjs
```

This creates a disposable local PostgreSQL database shaped like the production Stripe baseline, applies:

1. `20261223170000_stripe_marketplace_schema_port_v1.sql`
2. `20261223170500_stripe_webhook_observation_v3_port.sql`
3. `20261223171000_stripe_guardian_owned_connect_v1.sql`
4. `20261223174000_stripe_reversals_disputes_reconciliation_age18.sql`

then runs, inside `begin … rollback`:

- `stripe_guardian_connect_adversarial_test.sql` (42 cases)
- `stripe_completion_adversarial_test.sql` (11 cases)
- `stripe_webhook_replay_test.sql`

Result:

```
SQL assertions: 53 pass, 0 fail
```

Webhook replay output:

```
1 claimed=true
2 claimed=false (duplicate)
3 stripe_webhook_replay_payload_mismatch
4 stripe_environment_mismatch
```

## Not run / not counted as passing

| Suite | Status | Reason |
| --- | --- | --- |
| Hosted Stripe sandbox E2E (`scripts/stripe-sandbox-e2e.ps1`) | NOT RUN | `QA_*` secrets absent. Skipped hosted jobs are not passes. |
| Hosted Connect preflight | NOT RUN | Same missing QA secrets / deployed webhook destination. |
| Docker production-replica `scripts/qa/replica/build-and-test.sh` | NOT RUN | Docker is not available on this VM. Local PostgreSQL replay was used instead. |
| Generic-chain `supabase db reset` Stripe regression | NOT RUN | Requires local Supabase/Docker. |
| Live-mode charges, transfers, refunds, payouts | NOT RUN | Forbidden. Live flags remain false. |

## Remaining sandbox E2E prerequisites

1. Configure hosted test-project secrets named with the `QA_*` convention used by CI (Stripe test secret/restricted key, publishable key, platform webhook secret, Connect webhook secret, operations secret). Values must never be committed or printed.
2. Register a v2 thin event destination for Accounts v2 Connect notifications against the deployed `stripe-webhook` function.
3. Keep `MORT_STRIPE_MODE=sandbox` and all live approval flags false during QA.
4. Use synthetic `@qa.mortapp.org` guardian/teen fixtures only.
5. Re-run hosted funding → transfer → reversal → refund → dispute → payout reconciliation and capture signed webhook evidence.

Until those prerequisites exist, sandbox E2E remains unverified.
