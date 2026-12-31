import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const generic = readFileSync(
  new URL("../../supabase/migrations/20261224150000_teen_school_email_adult_transfer.sql", import.meta.url),
  "utf8",
);
const production = readFileSync(
  new URL("../../supabase/production-baseline-migrations/20261224150000_teen_school_email_adult_transfer.sql", import.meta.url),
  "utf8",
);
const pending = readFileSync(
  new URL("../../supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt", import.meta.url),
  "utf8",
);

test("generic and production school-email migrations transfer personal-email teens to adult", () => {
  for (const sql of [generic, production]) {
    assert.match(sql, /private\.is_school_email/);
    assert.match(sql, /gmail\.com/);
    assert.match(sql, /agentmail\.to/);
    assert.match(sql, /like '%\.edu'/);
    assert.match(sql, /transfer_teen_without_school_email/);
    assert.match(sql, /get_my_teen_email_policy_v1/);
    assert.match(sql, /role_transferred_to_adult/);
    assert.doesNotMatch(sql, /'self_reported'/);
    assert.doesNotMatch(sql, /disable row level security/i);
  }
});

test("production pending approval stages the school-email transfer migration", () => {
  assert.match(pending, /20261224150000_teen_school_email_adult_transfer\.sql/);
  assert.match(production, /is_approved_school_email/);
  assert.match(production, /select private\.is_school_email\(p_email\)/);
});
