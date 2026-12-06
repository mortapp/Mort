import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261031234200_user_blocks_read_compatibility_view.sql", import.meta.url),
  "utf8",
);

test("generic schema exposes user_blocks through a security-invoker view over blocks", () => {
  assert.match(migration, /create view public\.user_blocks\s+with \(security_invoker = true\)/i);
  assert.match(migration, /blocker_id,[\s\S]*blocked_id,[\s\S]*null::text as reason,[\s\S]*created_at/i);
  assert.match(migration, /from public\.blocks/i);
});

test("production physical user_blocks table is left unchanged", () => {
  assert.match(migration, /if v_kind is null then[\s\S]*create view public\.user_blocks/i);
  assert.match(migration, /elsif v_kind not in \('r', 'p'\) then/i);
  assert.match(migration, /if v_kind = 'v' then/i);
  assert.doesNotMatch(migration, /alter table public\.user_blocks/i);
});

test("compatibility view is read-only and preserves underlying participant RLS", () => {
  assert.match(migration, /revoke all on table public\.user_blocks from public, anon, authenticated, service_role/i);
  assert.match(migration, /grant select on table public\.user_blocks to authenticated, service_role/i);
  assert.match(migration, /security_invoker = true/i);
  assert.doesNotMatch(migration, /grant (insert|update|delete).*user_blocks/i);
});
