import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const migrationPath = path.resolve(
  import.meta.dirname,
  '../../supabase/production-baseline-migrations/20261203150000_harden_staff_role_active_status.sql',
);
const migration = fs.readFileSync(migrationPath, 'utf8');
const executableSql = migration.replace(/^--.*$/gm, '');
const aclRepairPath = path.resolve(
  import.meta.dirname,
  '../../supabase/production-baseline-migrations/20261204010000_restore_authenticated_staff_role_helper_execute.sql',
);
const aclRepair = fs.readFileSync(aclRepairPath, 'utf8');
const appliedLedger = fs.readFileSync(
  path.resolve(import.meta.dirname, '../../supabase/production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt'),
  'utf8',
);
const resolvedLedger = fs.readFileSync(
  new URL('../../supabase/production-baseline-migrations/RESOLVED_FROM_PENDING_2026-12-12.md', import.meta.url),
  'utf8',
);
const pendingLedger = fs.readFileSync(
  path.resolve(import.meta.dirname, '../../supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt'),
  'utf8',
);
const fixedNow = Date.parse('2026-12-03T12:00:00.000Z');

function hasStaffRole({ uid, profile, assignedRoles, requiredRoles, now = fixedNow }) {
  if (!uid || !profile || profile.id !== uid) return false;
  if (profile.account_status !== 'active') return false;
  if (profile.blocked_until && Date.parse(profile.blocked_until) >= now) return false;
  return assignedRoles.some((role) => requiredRoles.includes(role));
}

const activeStaff = { id: 'staff-1', account_status: 'active', blocked_until: null };

for (const [name, input, expected] of [
  ['active staff with requested role',
    { uid: 'staff-1', profile: activeStaff, assignedRoles: ['moderator'], requiredRoles: ['admin', 'moderator'] }, true],
  ['suspended staff',
    { uid: 'staff-1', profile: { ...activeStaff, account_status: 'suspended' }, assignedRoles: ['moderator'], requiredRoles: ['moderator'] }, false],
  ['closed staff',
    { uid: 'staff-1', profile: { ...activeStaff, account_status: 'closed' }, assignedRoles: ['moderator'], requiredRoles: ['moderator'] }, false],
  ['pending staff',
    { uid: 'staff-1', profile: { ...activeStaff, account_status: 'pending' }, assignedRoles: ['moderator'], requiredRoles: ['moderator'] }, false],
  ['staff with an active temporary block',
    { uid: 'staff-1', profile: { ...activeStaff, blocked_until: '2026-12-03T12:30:00.000Z' }, assignedRoles: ['moderator'], requiredRoles: ['moderator'] }, false],
  ['staff whose temporary block has expired',
    { uid: 'staff-1', profile: { ...activeStaff, blocked_until: '2026-12-03T11:59:59.000Z' }, assignedRoles: ['moderator'], requiredRoles: ['moderator'] }, true],
  ['staff blocked exactly through the current instant',
    { uid: 'staff-1', profile: { ...activeStaff, blocked_until: '2026-12-03T12:00:00.000Z' }, assignedRoles: ['moderator'], requiredRoles: ['moderator'] }, false],
  ['revoked role',
    { uid: 'staff-1', profile: activeStaff, assignedRoles: [], requiredRoles: ['moderator'] }, false],
  ['role changed away from requested role',
    { uid: 'staff-1', profile: activeStaff, assignedRoles: ['admin'], requiredRoles: ['moderator'] }, false],
  ['unauthenticated caller',
    { uid: null, profile: activeStaff, assignedRoles: ['admin'], requiredRoles: ['admin'] }, false],
  ['profile for a different caller',
    { uid: 'staff-2', profile: activeStaff, assignedRoles: ['admin'], requiredRoles: ['admin'] }, false],
]) {
  test(`staff authorization: ${name}`, () => {
    assert.equal(hasStaffRole(input), expected);
  });
}

test('migration safely adds nullable block-expiry metadata before using it', () => {
  assert.match(
    migration,
    /alter table public\.profiles\s+add column if not exists blocked_until timestamptz/i,
  );
  assert.match(migration, /comment on column public\.profiles\.blocked_until/i);
  assert.match(migration, /profile\.account_status = 'active'/);
  assert.match(
    executableSql,
    /profile\.blocked_until is null\s+or profile\.blocked_until < now\(\)/i,
  );
});

test('staff-role check is caller-bound, least-privilege, and uses a fixed search path', () => {
  assert.match(migration, /join public\.profiles profile on profile\.id = ur\.user_id/);
  assert.match(migration, /\(select auth\.uid\(\)\) is not null/);
  assert.match(migration, /ur\.user_id = \(select auth\.uid\(\)\)/);
  assert.match(migration, /ur\.role = any\(required_roles\)/);
  assert.match(migration, /set search_path = ''/);
  assert.match(
    migration,
    /revoke all on function private\.has_staff_role\(public\.mort_role\[\]\)\s+from public, anon, authenticated/i,
  );
  assert.match(
    migration,
    /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\)\s+to authenticated/i,
  );
  assert.doesNotMatch(migration, /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\)\s+to anon/i);
});


test('already-applied staff hardening is recorded as applied, not pending', () => {
  assert.match(appliedLedger, /20261203150000_harden_staff_role_active_status\.sql/);
  assert.doesNotMatch(pendingLedger, /20261203150000_harden_staff_role_active_status\.sql/);
  // Resolved 2026-12-12: production ACL already matched the forward repair.
  assert.doesNotMatch(pendingLedger, /20261204010000_restore_authenticated_staff_role_helper_execute\.sql/);
  assert.match(resolvedLedger, /20261204010000_restore_authenticated_staff_role_helper_execute\.sql` \| superseded/);
});

test('forward ACL repair allows authenticated RLS evaluation but keeps anon denied', () => {
  assert.match(
    aclRepair,
    /revoke all on function private\.has_staff_role\(public\.mort_role\[\]\)\s+from public, anon/i,
  );
  assert.match(
    aclRepair,
    /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\)\s+to authenticated/i,
  );
  assert.doesNotMatch(aclRepair, /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\)\s+to anon/i);
  assert.doesNotMatch(aclRepair, /create or replace function private\.has_staff_role/i);
});
