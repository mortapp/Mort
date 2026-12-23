import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261203230000_admin_safety_report_review_rpc.sql',
  import.meta.url,
));
const migration = readFileSync(migrationPath, 'utf8');

test('public report-review endpoint is invoker-only and authenticated-only', () => {
  assert.match(migration, /create or replace function public\.admin_update_safety_report_v1/i);
  assert.match(migration, /language sql\s+security invoker\s+set search_path = ''/i);
  assert.match(
    migration,
    /revoke all on function public\.admin_update_safety_report_v1\(uuid, text, text, text\)\s+from public, anon/i,
  );
  assert.match(
    migration,
    /grant execute on function public\.admin_update_safety_report_v1\(uuid, text, text, text\)\s+to authenticated/i,
  );
});

test('private mutation requires an authenticated active admin or moderator', () => {
  assert.match(migration, /security definer\s+set search_path = ''/i);
  assert.match(
    migration,
    /v_actor is null[\s\S]*?private\.has_staff_role\(array\['admin', 'moderator'\]::public\.mort_role\[\]\)/i,
  );
});

test('status, severity, and audit reason are validated server-side', () => {
  assert.match(migration, /p_status not in \('open', 'triaged', 'investigating', 'resolved', 'dismissed'\)/i);
  assert.match(migration, /p_severity not in \('low', 'normal', 'high', 'critical'\)/i);
  assert.match(migration, /char_length\(v_reason\) < 10 or char_length\(v_reason\) > 1000/i);
});

test('report update and audit record are part of the same transaction', () => {
  const updateIndex = migration.indexOf('update public.safety_reports');
  const auditIndex = migration.indexOf('insert into public.admin_audit_log');
  assert.ok(updateIndex >= 0, 'missing report update');
  assert.ok(auditIndex > updateIndex, 'audit event must follow the locked report update');
  assert.match(migration, /'safety_report_review_updated'/);
  assert.match(migration, /'before'[\s\S]*?'after'/);
});

test('closing and reopening a report maintains resolved_at consistently', () => {
  assert.match(
    migration,
    /when p_status in \('resolved', 'dismissed'\) then coalesce\(resolved_at, now\(\)\)\s+else null/i,
  );
});
