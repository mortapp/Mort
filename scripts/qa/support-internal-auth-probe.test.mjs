import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/production-baseline-migrations/20261122154000_support_internal_auth_probe.sql", import.meta.url),
  "utf8",
);

test("support internal authorization is service-role-only and fail-closed", () => {
  assert.match(migration, /create function public\.support_internal_authorize\(\)\s*returns boolean/i);
  assert.match(migration, /language sql\s+stable\s+security invoker\s+set search_path = ''/i);
  assert.match(migration, /select coalesce\(\(select auth\.role\(\)\) = 'service_role', false\)/i);
  assert.match(
    migration,
    /revoke all on function public\.support_internal_authorize\(\) from public, anon, authenticated/i,
  );
  assert.match(
    migration,
    /grant execute on function public\.support_internal_authorize\(\) to service_role/i,
  );
  assert.doesNotMatch(migration, /security definer/i);
});
