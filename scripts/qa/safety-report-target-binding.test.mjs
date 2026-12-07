import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261101023000_safety_reports_server_only_idempotent.sql',
  import.meta.url,
));
const migration = readFileSync(migrationPath, 'utf8');
const schemaPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261101022000_restore_safety_reports_clean_schema_base.sql',
  import.meta.url,
));
const readPolicyPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261203151000_restore_safety_reports_reporter_staff_read_policy.sql',
  import.meta.url,
));
const subcategoryPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261101022500_add_safety_report_reported_category.sql',
  import.meta.url,
));
const baselineSubcategoryPath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261206120000_add_safety_report_reported_category.sql',
  import.meta.url,
));
const schema = readFileSync(schemaPath, 'utf8');
const readPolicy = readFileSync(readPolicyPath, 'utf8');
const subcategoryMigration = readFileSync(subcategoryPath, 'utf8');
const baselineSubcategoryMigration = readFileSync(baselineSubcategoryPath, 'utf8');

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

test('app safety categories are accepted and mapped into the production-safe group while preserving the exact reason', () => {
  const body = reportFunction();
  assert.match(body, /v_reported_category = '' or v_reported_category not in \(/i);
  for (const category of [
    'threats', 'stalking', 'child_safety_concern', 'personal_information_request',
    'unsafe_job_conditions', 'off_platform_pressure', 'sexual_conduct',
    'inappropriate_images', 'weapons', 'identity_mismatch', 'other_urgent_concern',
  ]) {
    assert.ok(body.includes("'" + category + "'"), 'server allowlist is missing ' + category);
  }
  assert.match(body, /v_category := case[\s\S]*?then 'harassment'[\s\S]*?then 'inappropriate_content'[\s\S]*?then 'scam'[\s\S]*?then 'payment'[\s\S]*?then 'privacy'[\s\S]*?then 'unsafe_meeting'[\s\S]*?then 'underage_concern'/i);
  assert.match(body, /v_existing\.reported_category is distinct from v_reported_category/i);
  assert.match(
    body,
    /application_id, category, reported_category, description, status, severity, immediate_danger/i,
  );
  assert.match(
    body,
    /p_target_review_id, p_application_id, v_category, v_reported_category, clean_details, 'open'/i,
  );
});

test('submitters cannot self-assign moderation priority; legacy moderate input remains accepted', () => {
  const body = reportFunction();
  const insertAt = body.indexOf('insert into public.safety_reports');
  assert.ok(insertAt >= 0, 'missing safety report insert');
  const insertBody = body.slice(insertAt);
  assert.match(
    insertBody,
    /v_category, v_reported_category, clean_details, 'open',\s*v_server_severity,\s*coalesce\(p_immediate_danger, false\)/i,
  );
  assert.match(body, /if coalesce\(p_immediate_danger, false\) then\s+v_server_severity := 'critical'/i);
  assert.match(body, /v_reported_category in \([\s\S]*?'child_safety_concern'[\s\S]*?then\s+v_server_severity := 'high'/i);
  assert.doesNotMatch(insertBody, /p_severity/i);
  assert.match(
    body,
    /p_severity is null or p_severity not in \('low', 'moderate', 'normal', 'high', 'critical'\)/i,
    'accept the real Flutter/iOS severity contract without granting users priority control',
  );
  assert.doesNotMatch(
    body,
    /v_existing\.severity\s+is distinct from\s+p_severity/i,
    'staff changes to severity must not break idempotent replay',
  );
});

test('clean and production baseline schemas retain the exact submitted reason in a constrained field', () => {
  assert.match(schema, /reported_category text not null default 'other_urgent_concern'/i);
  assert.match(schema, /safety_reports_reported_category_check/i);
  assert.match(subcategoryMigration, /add column if not exists reported_category text not null/i);
  assert.match(subcategoryMigration, /safety_reports_reported_category_check/i);
  assert.equal(subcategoryMigration, baselineSubcategoryMigration);
});

test('clean replay creates the production-compatible safety_reports base table before its RPC migration', () => {
  assert.match(schema, /create table if not exists public\.safety_reports/i);
  assert.match(schema, /reporter_id uuid not null references public\.profiles/i);
  assert.match(schema, /application_id uuid references public\.applications\(id\)/i);
  assert.match(schema, /confidential_safety_feedback boolean not null default false/i);
  assert.match(schema, /client_request_id uuid/i);
  assert.match(schema, /enable row level security/i);
  assert.match(schema, /force row level security/i);
  assert.match(schema, /revoke all on table public\.safety_reports from public, anon, authenticated/i);
  assert.match(schema, /grant select on table public\.safety_reports to authenticated/i);
});

test('report reads are restricted to the reporter or active admin/moderator', () => {
  assert.match(readPolicy, /create policy reports_select_reporter_or_staff/i);
  assert.match(readPolicy, /reporter_id = \(select auth\.uid\(\)\)/i);
  assert.match(readPolicy, /private\.has_staff_role\([\s\S]*?'admin'::public\.mort_role[\s\S]*?'moderator'::public\.mort_role/i);
  assert.doesNotMatch(readPolicy, /for insert|for update|for delete/i);
});


test('a forward migration updates the already-applied production RPC rather than relying on edited history', () => {
  const forwardPath = fileURLToPath(new URL(
    '../../supabase/migrations/20261206235704_safety_report_common_job_context_binding.sql',
    import.meta.url,
  ));
  const forward = readFileSync(forwardPath, 'utf8');
  const start = forward.indexOf('CREATE OR REPLACE FUNCTION public.submit_safety_report_v2(');
  const end = forward.indexOf('$function$;', start);
  assert.ok(start >= 0 && end > start, 'forward migration must replace the live safety report RPC');
  const body = forward.slice(start, end);
  assert.match(body, /v_context_job_id := p_target_job_id/i);
  assert.equal((body.match(/v_context_job_id is distinct from v_related_job_id/gi) ?? []).length, 3);
  assert.equal((body.match(/v_context_found and v_context_job_id is distinct from v_related_job_id/gi) ?? []).length, 3);
  assert.match(body, /report_target_context_mismatch/);
  assert.match(forward, /REVOKE EXECUTE ON FUNCTION public\.submit_safety_report_v2\([\s\S]*?FROM PUBLIC, anon/i);
  assert.match(forward, /GRANT EXECUTE ON FUNCTION public\.submit_safety_report_v2\([\s\S]*?TO authenticated, service_role/i);
});
