import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261205045000_support_authorize_fail_closed.sql", import.meta.url),
  "utf8",
);

test("support schema readiness probe uses non-reserved catalog aliases", () => {
  assert.match(migration, /from pg_proc as proc\s+join pg_namespace as ns/i);
  assert.match(migration, /where ns\.nspname = 'public'\s+and proc\.proname = 'support_begin_chat'/i);
  assert.doesNotMatch(migration, /from pg_proc function\b|join pg_namespace namespace\b/i);
});

test("support schema readiness probe is service-role-only and fail-closed", () => {
  assert.match(migration, /create or replace function public\.support_internal_authorize\(\)/i);
  assert.match(migration, /to_regclass\('public\.support_tickets'\) is not null/i);
  assert.match(migration, /to_regclass\('public\.support_ticket_messages'\) is not null/i);
  assert.match(migration, /revoke all on function public\.support_internal_authorize\(\) from public, anon, authenticated/i);
  assert.match(migration, /grant execute on function public\.support_internal_authorize\(\) to service_role/i);
});
