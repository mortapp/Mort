import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const sql = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261223210000_safety_report_incident_cases.sql'),
  'utf8',
);

test('generic safety reports open independent incident cases', () => {
  assert.match(sql, /create trigger safety_reports_create_incident_case/);
  assert.match(sql, /initial_safety_report_id/);
  assert.match(sql, /'incident_id', v_incident\.id/);
  assert.match(sql, /'immediate_danger_guidance'/);
  assert.doesNotMatch(sql, /disable row level security/i);
  assert.doesNotMatch(sql, /::public\.mort_job_status/);
});
