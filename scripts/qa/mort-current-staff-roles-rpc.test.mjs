import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261207180500_mort_current_staff_roles_rpc.sql", import.meta.url),
  "utf8",
);
const migrationCode = migration.replace(/--[^\n]*/g, "");

test("current staff role RPC is caller-bound and exposes only booleans", () => {
  assert.match(migration, /create or replace function public\.mort_current_staff_roles_v1\(\)/i);
  assert.match(migration, /returns jsonb/i);
  assert.match(migration, /security invoker/i);
  assert.match(migration, /private\.has_staff_role\(array\['admin'\]/i);
  assert.match(migration, /private\.has_staff_role\(array\['moderator'\]/i);
  assert.match(migration, /'is_admin'/i);
  assert.match(migration, /'is_moderator'/i);
  assert.doesNotMatch(migrationCode, /p_user_id|p_target_user_id|auth\.uid\(\)\s*,/i);
});

test("current staff role RPC is authenticated-only", () => {
  assert.match(migration, /revoke all on function public\.mort_current_staff_roles_v1\(\) from public, anon/i);
  assert.match(migration, /grant execute on function public\.mort_current_staff_roles_v1\(\) to authenticated/i);
  assert.doesNotMatch(migration, /grant execute on function public\.mort_current_staff_roles_v1\(\) to [^;]*anon/i);
});
