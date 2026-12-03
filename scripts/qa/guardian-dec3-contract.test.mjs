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

test('safety-ping visibility is self-contained for clean migration replay', () => {
  const match = guardian.match(
    /create or replace function private\.safety_ping_still_visible[\s\S]*?\$fn\$;/,
  );
  assert.ok(match, 'safety-ping visibility function must exist in the Guardian migration');
  assert.match(match[0], /from public\.guardian_links gl/);
  assert.match(match[0], /join public\.profiles guardian_profile/);
  assert.match(match[0], /join auth\.users guardian_auth/);
  assert.match(match[0], /guardian_profile\.account_status = 'active'/);
  assert.match(match[0], /guardian_auth\.email_confirmed_at is not null/);
  assert.doesNotMatch(match[0], /private\.is_eligible_guardian_of/,
    'migration must not call a helper created only by a later migration');
});
