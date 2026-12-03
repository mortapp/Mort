import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const guardian = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203142405_guardian_optionality_unlink_legacy_consent.sql'),
  'utf8',
);
const eligibleGuardian = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261203142300_restore_guardian_eligibility_helper_source_parity.sql'),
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

test('staff helper source requires active profile without referencing an absent blocked_until column', () => {
  assert.match(staff, /profile\.account_status = 'active'/);
  assert.doesNotMatch(staff, /profile\.blocked_until/);
  assert.match(staff, /set search_path = ''/);
});

test('guardian eligibility helper is defined in the source migration chain and remains internal-only', () => {
  assert.match(eligibleGuardian, /create or replace function private\.is_eligible_guardian_of\(p_guardian uuid, p_teen uuid\)/);
  assert.match(eligibleGuardian, /set search_path to ''/);
  assert.match(eligibleGuardian, /revoke all on function private\.is_eligible_guardian_of\(uuid, uuid\)\s+from public, anon, authenticated, service_role/);
  assert.ok(guardian.includes('private.is_eligible_guardian_of'));
});
