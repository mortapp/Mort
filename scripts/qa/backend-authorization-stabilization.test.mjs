import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');

function read(rel) {
  return fs.readFileSync(path.join(root, rel), 'utf8');
}

test('ops generic chain keeps the verification-intake migration and omits production-only guardian files', () => {
  assert.equal(
    fs.existsSync(path.join(root, 'supabase/migrations/20261203142405_guardian_optionality_unlink_legacy_consent.sql')),
    false,
  );
  assert.equal(
    fs.existsSync(path.join(root, 'supabase/migrations/20261203143819_fk_indexes_and_guardian_probe_grants.sql')),
    false,
  );
  assert.equal(
    fs.existsSync(path.join(root, 'supabase/migrations/20261204003000_close_verification_intake_until_second_approval.sql')),
    true,
  );
  assert.equal(
    fs.existsSync(path.join(root, 'supabase/migrations/20261203160000_guardian_eligibility_helper_source.sql')),
    true,
  );
});

test('generic stabilization binds admin checks to staff roles and teen ages 13-17', () => {
  const sql = read('supabase/migrations/20261223180000_backend_authorization_stabilization.sql');
  assert.match(sql, /private\.has_staff_role\(array\['admin'\]::public\.mort_role\[\]\)/);
  assert.match(sql, /private\.is_minor_teen\(p_user_id\)/);
  assert.match(sql, /alter table public\.team_hustles enable row level security/);
  assert.match(sql, /revoke all privileges on table public\.team_hustles from public, anon, authenticated/);
  assert.doesNotMatch(sql, /using\s*\(\s*true\s*\)/i);
});

test('production stabilization and client-contract migrations stay pending and do not disable RLS', () => {
  const pending = read('supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt');
  assert.match(pending, /20261223181000_backend_authorization_stabilization\.sql/);
  assert.match(pending, /20261223182000_production_client_contract_compat\.sql/);
  assert.match(pending, /20261223201000_staff_ops_and_guardian_pause_compat\.sql/);
  const staff = read('supabase/production-baseline-migrations/20261223201000_staff_ops_and_guardian_pause_compat.sql');
  assert.match(staff, /from public\.safety_reports report/);
  assert.match(staff, /mort_set_guardian_pause_v1/);
  assert.match(staff, /private\.has_staff_role/);
  assert.doesNotMatch(staff, /disable row level security/i);
  assert.match(pending, /20261223160000_teen_ads_profile_and_ping_guards\.sql/);
  const sql = read('supabase/production-baseline-migrations/20261223181000_backend_authorization_stabilization.sql');
  assert.match(sql, /is_eligible_guardian_of/);
  assert.match(sql, /between 13 and 17/);
  assert.match(sql, /grant execute on function private\.is_fully_consented_guardian\(uuid\) to authenticated, service_role/);
  assert.doesNotMatch(sql, /disable row level security/i);
  const compat = read('supabase/production-baseline-migrations/20261223182000_production_client_contract_compat.sql');
  assert.match(compat, /create or replace function public\.unblock_user/);
  assert.match(compat, /create or replace function public\.update_my_profile/);
  assert.doesNotMatch(compat, /disable row level security/i);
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
  assert.match(push, /push_service_role_required/);
  assert.match(push, /push_recipient_mismatch/);
  assert.match(push, /isServiceRoleBearer/);
  const vault = read('supabase/functions/document-vault-access/index.ts');
  assert.match(vault, /maximumBodyBytes/);
  assert.match(vault, /413/);
  assert.match(vault, /PayloadTooLargeError/);
});

test('Flutter unblock and block-list clients speak the production contract', () => {
  const safety = read('flutter_mort/lib/data/repositories/safety_repository.dart');
  assert.match(safety, /unblock_user_v2/);
  assert.match(safety, /user_blocks/);
});
