import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');

function read(rel) {
  return fs.readFileSync(path.join(root, rel), 'utf8');
}

test('local Supabase start enables the support runtime only through a gitignored env file', () => {
  const start = read('scripts/local-supabase-start.ps1');
  assert.match(start, /SUPPORT_SCHEMA_READY=true/);
  assert.match(start, /supabase\\functions\\\.env/);
  assert.match(read('.gitignore'), /supabase\/functions\/\.env/);
  assert.match(read('supabase/functions/support-chat/index.ts'), /supportSchemaReady/);
});

test('generic chain no longer contains production-only December migrations', () => {
  for (const name of [
    '20261203142405_guardian_optionality_unlink_legacy_consent.sql',
    '20261203143819_fk_indexes_and_guardian_probe_grants.sql',
    '20261204003000_close_verification_intake_until_second_approval.sql',
  ]) {
    assert.equal(fs.existsSync(path.join(root, 'supabase/migrations', name)), false, name);
    assert.equal(
      fs.existsSync(path.join(root, 'supabase/production-baseline-migrations', name)),
      true,
      name,
    );
  }
});

test('generic stabilization binds admin checks to staff roles and teen ages 13-17', () => {
  const sql = read('supabase/migrations/20261223180000_backend_authorization_stabilization.sql');
  assert.match(sql, /private\.has_staff_role\(array\['admin'\]::public\.mort_role\[\]\)/);
  assert.match(sql, /private\.is_minor_teen\(p_user_id\)/);
  assert.match(sql, /alter table public\.team_hustles enable row level security/);
  assert.match(sql, /revoke all privileges on table public\.team_hustles from public, anon, authenticated/);
  assert.doesNotMatch(sql, /using\s*\(\s*true\s*\)/i);
});

test('production stabilization migration stays pending and does not disable RLS', () => {
  const pending = read('supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt');
  assert.match(pending, /20261223181000_backend_authorization_stabilization\.sql/);
  const sql = read('supabase/production-baseline-migrations/20261223181000_backend_authorization_stabilization.sql');
  assert.match(sql, /is_eligible_guardian_of/);
  assert.match(sql, /between 13 and 17/);
  assert.match(sql, /grant execute on function private\.is_fully_consented_guardian\(uuid\) to authenticated, service_role/);
  assert.doesNotMatch(sql, /disable row level security/i);
});

test('edge function JWT configuration covers webhook and privileged entrypoints', () => {
  const config = read('supabase/config.toml');
  assert.match(config, /\[functions\.verification-provider-event\][\s\S]*verify_jwt = false/);
  assert.match(config, /\[functions\.document-vault-access\][\s\S]*verify_jwt = true/);
  assert.match(config, /\[functions\.send-push\][\s\S]*verify_jwt = true/);
});

test('send-push and document vault reject incomplete authorization or oversized bodies', () => {
  const push = read('supabase/functions/send-push/index.ts');
  assert.match(push, /Bearer\\s\+/);
  const vault = read('supabase/functions/document-vault-access/index.ts');
  assert.match(vault, /maximumBodyBytes/);
  assert.match(vault, /413/);
});
