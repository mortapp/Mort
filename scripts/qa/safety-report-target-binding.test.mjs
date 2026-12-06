import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261101023000_safety_reports_server_only_idempotent.sql',
  import.meta.url,
));
const migration = readFileSync(migrationPath, 'utf8');

function reportFunction() {
  const start = migration.indexOf('CREATE OR REPLACE FUNCTION public.submit_safety_report_v2(');
  const end = migration.indexOf('$function$;', start);
  assert.ok(start >= 0 && end > start, 'submit_safety_report_v2 definition is missing');
  return migration.slice(start, end);
}

test('a user target attached to a job must be the poster, applicant counterpart, or same-job conversation participant', () => {
  const body = reportFunction();
  assert.match(body, /p_target_user_id is null\s+or job\.poster_id = p_target_user_id/i);
  assert.match(
    body,
    /job\.poster_id = reporter[\s\S]*?application\.job_id = job\.id[\s\S]*?application\.applicant_id = p_target_user_id/i,
  );
  assert.match(
    body,
    /reporter_member\.user_id = reporter[\s\S]*?target_member\.user_id = p_target_user_id[\s\S]*?conversation\.job_id = job\.id/i,
  );
});

test('job, application, message, and review IDs must resolve to one common job context', () => {
  const body = reportFunction();
  assert.match(body, /v_context_job_id := p_target_job_id/i);
  assert.match(body, /select application\.job_id into v_related_job_id[\s\S]*?where application\.id = p_application_id/i);
  assert.match(body, /select conversation\.job_id into v_related_job_id[\s\S]*?where message\.id = p_target_message_id/i);
  assert.match(body, /select review\.job_id into v_related_job_id[\s\S]*?where review\.id = p_target_review_id/i);
  assert.equal(
    (body.match(/v_context_job_id is distinct from v_related_job_id/gi) ?? []).length,
    3,
    'every additional context object must be compared against the first supplied job context',
  );
  assert.match(body, /report_target_context_mismatch/);
});

test('context comparison distinguishes an explicit NULL-job conversation from an absent context', () => {
  const body = reportFunction();
  assert.match(body, /v_context_found boolean := false/i);
  assert.match(body, /v_context_found := p_target_job_id is not null/i);
  assert.equal(
    (body.match(/v_context_found and v_context_job_id is distinct from v_related_job_id/gi) ?? []).length,
    3,
  );
});

test('user-only and job-only reports remain possible without fabricated cross-target IDs', () => {
  const body = reportFunction();
  assert.match(body, /p_target_user_id is null[\s\S]*?job\.poster_id = p_target_user_id/i);
  assert.match(body, /p_target_job_id is not null and not exists/i);
  assert.match(body, /p_target_user_id = reporter/i);
});
