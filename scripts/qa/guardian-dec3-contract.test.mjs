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


test('guardian unlink supports legacy and production link columns', () => {
  const match = guardian.match(
    /create or replace function public\.unlink_guardian\(p_link_id uuid\)[\s\S]*?\$fn\$;/,
  );
  assert.ok(match, 'unlink_guardian function must exist in the Guardian migration');
  for (const token of [
    "to_jsonb(gl)->>'guardian_user_id'",
    "to_jsonb(gl)->>'guardian_id'",
    "to_jsonb(gl)->>'teen_user_id'",
    "to_jsonb(gl)->>'teen_id'",
  ]) assert.ok(match[0].includes(token), "missing legacy-compatible link lookup: " + token);
  assert.doesNotMatch(match[0], /gl\.(?:guardian_user_id|guardian_id|teen_user_id|teen_id)\b/);
});

test('guardian pause cleanup is conditional on the complete optional pause schema', () => {
  const match = guardian.match(/do \$migration\$[\s\S]*?\$migration\$;/);
  assert.ok(match, 'migration-time cleanup must use a guarded DO block');
  assert.match(match[0], /information_schema\.columns/);
  assert.match(match[0], /count\(\*\) = 3/);
  assert.match(match[0], /guardian_paused/);
  assert.match(match[0], /guardian_paused_at/);
  assert.match(match[0], /guardian_paused_by/);
  assert.match(match[0], /execute \$sql\$/);
  assert.match(match[0], /not private\.is_eligible_guardian_of/);
  assert.doesNotMatch(
    guardian.slice(guardian.indexOf('do $migration$') + match[0].length),
    /update public\.profiles teen[\s\S]{0,120}guardian_paused/,
    'do not leave unguarded profile column references in the migration',
  );
});


test('guardian-required application acceptance supports legacy and current identity columns', () => {
  const match = guardian.match(
    /create or replace function public\.mort_accept_job_application\(p_application_id uuid\)[\s\S]*?\$fn\$;/,
  );
  assert.ok(match, 'mort_accept_job_application must exist in the Guardian migration');
  for (const token of [
    "to_jsonb(p)->>'date_of_birth'",
    "to_jsonb(p)->>'dob'",
    "to_jsonb(gl)->>'guardian_user_id'",
    "to_jsonb(gl)->>'guardian_id'",
    "to_jsonb(gl)->>'teen_user_id'",
    "to_jsonb(gl)->>'teen_id'",
    "teen_consent_at",
    "guardian_consent_at",
    "to_jsonb(guardian_profile)->>'date_of_birth'",
    "to_jsonb(guardian_profile)->>'dob'",
  ]) assert.ok(match[0].includes(token), "missing Guardian/age compatibility check: " + token);
  assert.doesNotMatch(match[0], /(?:p|guardian_profile)\.date_of_birth|gl\.(?:guardian_user_id|teen_user_id|teen_consent_at|guardian_consent_at)\b/);
});


test('Safety Ping notification cleanup and policies tolerate legacy notification schema', () => {
  const unlink = guardian.match(
    /create or replace function public\.unlink_guardian\(p_link_id uuid\)[\s\S]*?\$fn\$;/,
  );
  assert.ok(unlink);
  assert.match(unlink[0], /information_schema\.columns/);
  assert.match(unlink[0], /column_name = 'notification_type'/);
  assert.match(unlink[0], /execute \$sql\$/);
  const cleanup = guardian.match(/do \$migration\$[\s\S]*?guardian_link_inactive[\s\S]*?\$migration\$;/);
  assert.ok(cleanup, 'bulk notification redaction must be schema-guarded');
  assert.match(cleanup[0], /column_name = 'user_id'/);
  assert.match(cleanup[0], /column_name = 'notification_type'/);
  const policies = guardian.match(/do \$migration\$[\s\S]*?create policy notifications_update_self[\s\S]*?\$migration\$;/);
  assert.ok(policies, 'typed Safety Ping RLS policies must be created conditionally');
  assert.match(policies[0], /notification_type is distinct from 'safety_ping'/);
});
