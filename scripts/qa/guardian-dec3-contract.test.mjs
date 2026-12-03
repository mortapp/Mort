import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const guardian = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203142405_guardian_optionality_unlink_legacy_consent.sql'),
  'utf8',
);
const eligibleGuardian = fs.readFileSync(\n  path.join(root, 'supabase/migrations/20261203142300_restore_guardian_eligibility_helper_source_parity.sql'),\n  'utf8',\n);\nconst probes = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203143819_fk_indexes_and_guardian_probe_grants.sql'),
  'utf8',
);
const staff = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203150000_harden_staff_role_active_status.sql'),
  'utf8',
);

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

test('staff helper source requires active profile and unexpired block', () => {
  assert.match(staff, /profile\.account_status = 'active'/);
  assert.match(staff, /profile\.blocked_until is null or profile\.blocked_until < now\(\)/);
  assert.match(staff, /set search_path = ''/);
});

test('guardian eligibility helper is defined before its first use and remains internal-only', () => {
  assert.match(eligibleGuardian, /create or replace function private\\.is_eligible_guardian_of\\(p_guardian uuid, p_teen uuid\\)/);
  assert.match(eligibleGuardian, /set search_path to ''/);
  assert.match(eligibleGuardian, /revoke all on function private\\.is_eligible_guardian_of\\(uuid, uuid\\)\\s+from public, anon, authenticated, service_role/);
  assert.ok(guardian.indexOf('private.is_eligible_guardian_of') > -1);
});
