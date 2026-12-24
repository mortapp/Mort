import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (relative) => readFileSync(new URL(`../../${relative}`, import.meta.url), "utf8");

const production = read("supabase/production-baseline-migrations/20261223233000_pass2_stripe_schedule_payout_and_dispute_contract.sql");
const generic = read("supabase/migrations/20261223233000_pass2_stripe_schedule_payout_and_dispute_contract.sql");
const pending = read("supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt");
const reconcile = read("supabase/functions/stripe-reconcile-ledger/index.ts");

test("production chain restores the mort-web review_payment_dispute contract", () => {
  assert.match(production, /create or replace function public\.review_payment_dispute\(/);
  assert.match(production, /p_dispute_id uuid/);
  assert.match(production, /p_decision_type text/);
  assert.match(production, /p_rationale text/);
  assert.match(production, /p_recommended_amount_cents integer default null/);
  assert.match(production, /p_restrict_poster boolean default false/);
  assert.match(production, /p_restriction_type text default 'block_new_job_publication'/);
  assert.match(production, /p_restriction_expires_at timestamptz default null/);
  assert.match(production, /private\.has_staff_role\(array\['admin', 'moderator'\]/);
  assert.match(production, /grant execute on function public\.review_payment_dispute/);
  assert.doesNotMatch(production, /disable row level security/i);
});

test("payout status resolves guardian-owned accounts for teens without exposing provider ids", () => {
  for (const sql of [production, generic]) {
    assert.match(sql, /create or replace function public\.get_my_stripe_payout_status\(\)/);
    assert.match(sql, /stripe_guardian_recipient_mappings/);
    assert.match(sql, /payment_auth\.status = 'active'/);
    assert.doesNotMatch(sql, /provider_account_id/);
  }
  assert.match(generic, /account_owner/);
  assert.match(production, /'account_owner'/);
});

test("reconciliation schedule is installed disabled and recover leases before recount", () => {
  for (const sql of [production, generic]) {
    assert.match(sql, /enabled boolean not null default false/);
    assert.match(sql, /reconciliation_schedule_disabled/);
    assert.match(sql, /mort-stripe-reconcile-ledger/);
    assert.match(sql, /stripe_server_recover_stuck_webhook_leases_v1/);
    assert.match(sql, /stuck_lease_recovered/);
    assert.match(sql, /stripe_reconcile_operations_secret/);
    assert.doesNotMatch(sql, /jxbnrkasktbhtiujkhay/);
    assert.doesNotMatch(sql, /rakjydmgwwgtdislanbt/);
  }
  assert.match(pending, /20261223233000_pass2_stripe_schedule_payout_and_dispute_contract\.sql/);
  assert.match(reconcile, /stripe_server_recover_stuck_webhook_leases_v1/);
  assert.match(reconcile, /stripe_server_detect_stuck_webhook_leases_v1/);
  assert.ok(
    reconcile.indexOf("stripe_server_recover_stuck_webhook_leases_v1")
      < reconcile.indexOf("stripe_server_detect_stuck_webhook_leases_v1"),
  );
});
