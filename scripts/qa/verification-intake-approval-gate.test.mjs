import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261122153000_guard_verification_document_intake.sql',
  import.meta.url,
));
const migration = readFileSync(migrationPath, 'utf8');

test('real document collection requires a second false-by-default approval', () => {
  assert.match(
    migration,
    /add column if not exists verification_intake_approved boolean not null default false/i,
  );
  assert.match(
    migration,
    /and c\.real_document_collection\s+and c\.verification_intake_approved\s+and not c\.maintenance_mode/i,
  );
});

test('Storage insert authorization is restrictive and applies to authenticated uploads', () => {
  assert.match(
    migration,
    /create policy mort_verification_evidence_intake_gate on storage\.objects\s+as restrictive for insert to authenticated/i,
  );
  assert.match(migration, /private\.can_collect_my_verification_evidence\(\)/);
});

test('the submission RPC checks readiness before creating a verification case', () => {
  const gate = migration.indexOf('if not private.can_collect_my_verification_evidence() then');
  const insert = migration.indexOf('insert into public.verification_cases', gate);
  assert.ok(gate >= 0, 'missing server-side readiness gate');
  assert.ok(insert > gate, 'verification case insert must follow the readiness gate');
});

test('the submission RPC requires the uploaded object to belong to the caller', () => {
  assert.match(
    migration,
    /o\.bucket_id = 'verification-evidence'[\s\S]*?o\.name = p_evidence_path[\s\S]*?o\.owner_id = v_user::text/i,
  );
});

test('public release and mobile runtime status report effective readiness', () => {
  assert.match(
    migration,
    /'real_document_collection',\s*\(control\.real_document_collection and control\.verification_intake_approved\)/i,
  );
  assert.match(migration, /'verification_intake_approved', control\.verification_intake_approved/i);
  assert.match(migration, /create or replace function public\.get_runtime_feature_status\(\)/i);
  assert.match(
    migration,
    /'real_document_collection',\s*\(release\.real_document_collection and release\.verification_intake_approved\)/i,
  );
  assert.match(migration, /'verification_intake_approved', release\.verification_intake_approved/i);
  assert.match(migration, /security definer\s+set search_path = ''/i);
});
