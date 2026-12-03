import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261203240000_account_deletion_receipt_invoker_wrapper.sql',
  import.meta.url,
));
// Keep the public RPC invoker-only; the private receipt implementation stays outside PostgREST.\nconst migration = readFileSync(migrationPath, 'utf8');

test('public receipt lookup is an invoker-only wrapper', () => {
  assert.match(migration, /create or replace function public\.get_account_deletion_receipt_status\(p_receipt text\)/i);
  assert.match(migration, /language sql\s+security invoker\s+set search_path = ''/i);
  assert.match(migration, /revoke all on function public\.get_account_deletion_receipt_status\(text\)\s+from public/i);
  assert.match(migration, /grant execute on function public\.get_account_deletion_receipt_status\(text\)\s+to anon, authenticated/i);
});

test('SECURITY DEFINER receipt lookup is isolated in a non-PostgREST schema', () => {
  assert.match(migration, /create schema if not exists receipt_api/i);
  assert.match(migration, /revoke all on schema receipt_api from public/i);
  assert.match(migration, /grant usage on schema receipt_api to anon, authenticated/i);
  assert.match(migration, /create or replace function receipt_api\.get_account_deletion_receipt_status_internal/i);
  assert.match(migration, /security definer\s+set search_path = ''/i);
  assert.match(migration, /comment on schema receipt_api/i);
});

test('receipt lookup accepts only a 64-character lowercase hex token and returns status only', () => {
  assert.match(migration, /length\(p_receipt\) <> 64/i);
  assert.match(migration, /p_receipt !~ '\^\[0-9a-f\]\{64\}\$'/i);
  assert.match(migration, /r\.receipt_hash = extensions\.digest\(p_receipt, 'sha256'\)/i);
  assert.match(migration, /r\.receipt_expires_at > now\(\)/i);
  assert.match(migration, /jsonb_build_object\('status', v_status\)/i);
  assert.doesNotMatch(migration, /email|full_name|phone|address/i);
});
