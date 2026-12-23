import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261031233900_restore_job_safety_review_compatibility.sql',
  import.meta.url,
));
const sql = readFileSync(migrationPath, 'utf8');
const contractQa = readFileSync(new URL('../legal-trust-qa-suites.mjs', import.meta.url), 'utf8');

test('job safety review is nullable only by contract and defaults to pending', () => {
  assert.match(
    sql,
    /add column if not exists safety_review_status text not null default 'pending'/i,
  );
  assert.match(sql, /jobs_safety_review_status_check/i);
  assert.match(sql, /'pending', 'approved', 'rejected', 'flagged'/i);
});

test('open jobs require explicit safety approval', () => {
  assert.match(sql, /status::text <> 'open'\s+or safety_review_status = 'approved'/i);
  assert.match(sql, /cannot be opened until explicitly approved/i);
  assert.doesNotMatch(sql, /update public\.jobs\s+set safety_review_status\s*=\s*'approved'/i);
});

test('synthetic contract QA jobs satisfy review-first publication before opening', () => {
  assert.match(contractQa, /daylight_only, applications_open, safety_review_status, is_test, created_by_qa/);
  assert.match(contractQa, /'cash', 'after_completion', true, true, true, true, 'approved', true, true/);
});

test('compatibility migration is idempotent and preserves existing records', () => {
  assert.match(sql, /add column if not exists/i);
  assert.match(sql, /if not exists \([\s\S]*?conname = 'jobs_safety_review_status_check'/i);
  assert.match(sql, /if not exists \([\s\S]*?conname = 'jobs_check2'/i);
  assert.match(sql, /begin;[\s\S]*commit;/i);
});
