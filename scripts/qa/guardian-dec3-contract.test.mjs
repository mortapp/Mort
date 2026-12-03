import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const guardian = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203142405_guardian_optionality_unlink_legacy_consent.sql'),
  'utf8',
);
const probes = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203143819_fk_indexes_and_guardian_probe_grants.sql'),
  'utf8',
);
const staff = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203150000_harden_staff_role_active_status.sql'),
  'utf8',
);
const staffSql = staff.replace(/^--.*$/gm, '');

test('legacy guardian consent cannot be executed by client or service role', () => {
  assert.match(
    guardian,
    /revoke all on function public\.mort_set_guardian_consent\(uuid, boolean\) from public, anon, authenticated, service_role/,
  );
});

test('guardian probe helpers are not granted to public, anon, or authenticated', () => {
  assert.match(probes, /revoke all on function private\.is_guardian_paused\(uuid\) from public, anon, authenticated/);
  assert.match(probes, /revoke all on function private\.is_fully_consented_guardian\(uuid\) from public, anon, authenticated/);
});

test('staff helper requires active profile and uses only deployed profile fields', () => {
  assert.match(staff, /profile\.account_status = 'active'/);
  assert.doesNotMatch(staffSql, /blocked_until/);
  assert.match(staff, /set search_path = ''/);
  assert.match(staff, /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\) to authenticated/);
});

test('safety-ping visibility supports both legacy and production Guardian schemas', () => {
  const match = guardian.match(
    /create or replace function private\.safety_ping_still_visible[\s\S]*?\$fn\$;/,
  );
  assert.ok(match, 'safety-ping visibility function must exist in the Guardian migration');
  for (const token of [
    "to_jsonb(gl)->>'guardian_user_id'",
    "to_jsonb(gl)->>'guardian_id'",
    "to_jsonb(gl)->>'teen_user_id'",
    "to_jsonb(gl)->>'teen_id'",
    "to_jsonb(guardian_profile)->>'date_of_birth'",
    "to_jsonb(guardian_profile)->>'dob'",
    "teen_consent_at",
    "guardian_consent_at",
  ]) {
    assert.ok(match[0].includes(token), "missing compatibility/fail-closed guard: " + token);
  }
  assert.doesNotMatch(
    match[0],
    /gl\.(?:guardian_user_id|guardian_id|teen_user_id|teen_id|teen_consent_at|guardian_consent_at)\b/,
    'direct references to version-specific columns break clean migration replay',
  );
});
