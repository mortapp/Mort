import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261031234000_restore_mort_release_control_compatibility.sql", import.meta.url),
  "utf8",
);

test("release control preserves the production table contract and safe constraints", () => {
  for (const column of [
    "is_primary boolean primary key default true",
    "release_mode text not null",
    "maintenance_mode boolean not null default false",
    "public_marketplace_enabled boolean not null default false",
    "real_document_collection boolean not null default false",
    "updated_at timestamptz not null default now()",
  ]) assert.ok(migration.includes(column), "missing " + column);
  assert.match(migration, /check \(is_primary\)/i);
  assert.match(migration, /'production_public', 'unconfigured'/i);
});

test("clean reset seeds only a closed unconfigured release row", () => {
  assert.match(migration, /values \(true, 'unconfigured', true, false, false, now\(\)\)/i);
  assert.match(migration, /on conflict \(is_primary\) do nothing/i);
  assert.doesNotMatch(migration, /update public\.mort_release_control/i);
});

test("public clients can read status only and service role owns runtime control updates", () => {
  assert.match(migration, /alter table public\.mort_release_control enable row level security/i);
  assert.match(migration, /create policy mort_release_control_public_status_read/i);
  assert.match(migration, /using \(is_primary\)/i);
  assert.match(migration, /revoke all on table public\.mort_release_control\s+from public, anon, authenticated, service_role/i);
  assert.match(migration, /grant select on table public\.mort_release_control to anon, authenticated/i);
  assert.match(migration, /grant select, update on table public\.mort_release_control to service_role/i);
});
