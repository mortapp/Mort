import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261031232000_profiles_dob_compatibility.sql", import.meta.url),
  "utf8",
);

test("DOB compatibility preserves the existing dob column and adds date_of_birth", () => {
  assert.match(migration, /add column if not exists date_of_birth date/i);
  assert.match(migration, /set date_of_birth = dob/i);
  assert.doesNotMatch(migration, /drop column\s+dob|rename column\s+dob/i);
});

test("DOB compatibility synchronizes writes in either direction", () => {
  assert.match(migration, /new\.date_of_birth := new\.dob/i);
  assert.match(migration, /new\.dob := new\.date_of_birth/i);
  assert.match(migration, /MORT_PROFILE_DOB_CONFLICT/);
  assert.match(migration, /before insert or update of dob, date_of_birth/i);
});

test("DOB synchronization trigger cannot be invoked by client roles", () => {
  assert.match(migration, /revoke all on function private\.sync_profile_dob_compatibility\(\)\s+from public, anon, authenticated/i);
  assert.match(migration, /set search_path = ''/i);
});
