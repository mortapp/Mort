import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const generic = readFileSync(
  new URL("../../supabase/migrations/20261223220000_restore_reconciliation_lease_audit.sql", import.meta.url),
  "utf8",
);
const production = readFileSync(
  new URL("../../supabase/production-baseline-migrations/20261223220000_restore_reconciliation_lease_audit.sql", import.meta.url),
  "utf8",
);
const qa = readFileSync(new URL("../qa-stripe-observability.mjs", import.meta.url), "utf8");
const pending = readFileSync(
  new URL("../../supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt", import.meta.url),
  "utf8",
);

test("reconciliation lease functions restore stale-lease and completion audit events", () => {
  for (const sql of [generic, production]) {
    assert.match(sql, /stale_lease_reclaimed/);
    assert.match(sql, /reconciliation_lease_claimed/);
    assert.match(sql, /reconciliation_completed/);
    assert.match(sql, /attempt_count=attempt_count\+1/);
    assert.doesNotMatch(sql, /disable row level security/i);
  }
  assert.match(qa, /stripe_server_complete_reconciliation_v1\(uuid,uuid,text,text,integer,integer\)/);
  assert.match(pending, /20261223220000_restore_reconciliation_lease_audit\.sql/);
});
