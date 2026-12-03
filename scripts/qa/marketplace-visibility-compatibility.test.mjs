import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261101001500_hide_jobs_from_inactive_posters.sql", import.meta.url),
  "utf8",
);

test("marketplace visibility compares jobs and verification enums through text", () => {
  assert.match(migration, /j\.status::text = 'open'/i);
  assert.match(migration, /vc\.status::text = 'verified'/i);
  assert.match(migration, /v_job\.status::text <> 'open'/i);
  assert.match(migration, /v_profile\.role::text <> 'teen'/i);
  assert.doesNotMatch(migration, /public\.mort_job_status|public\.mort_verification_status|v_profile\.role\s*<>/i);
});

test("marketplace reads continue to enforce active posters, release state and verification", () => {
  assert.match(migration, /p\.account_status = 'active'/i);
  assert.match(migration, /v_release\.public_marketplace_enabled/i);
  assert.match(migration, /v_release\.maintenance_mode/i);
  assert.match(migration, /private\.has_staff_role/i);
});
