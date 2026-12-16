import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const generic = read("../../supabase/migrations/20261216160752_fix_completed_job_review_schema_compatibility.sql");
const production = read("../../supabase/production-baseline-migrations/20261206154213_add_review_role_request_and_dispute_evidence_submission.sql");

test("generic replay restores the production completed-job review contract", () => {
  assert.match(generic, /submit_review_v1\(\s*p_application_id uuid,\s*p_rating integer\s*\)[\s\S]*?returns jsonb/i);
  assert.match(generic, /security definer\s+set search_path to ''/i);
  assert.match(generic, /auth\.uid\(\)/i);
  assert.match(generic, /private\.is_active_user\(\)/i);
  assert.match(generic, /teen_user_id <> v_user[\s\S]*?adult_user_id <> v_user/i);
  assert.match(generic, /status <> 'completed'/i);
  assert.match(generic, /add column if not exists application_id uuid/i);
  assert.match(generic, /if not exists \([\s\S]*?attname = 'application_id'[\s\S]*?raise exception 'reviews_application_id_missing_after_compatibility_add'/i);
  assert.match(generic, /foreign key \(application_id\)[\s\S]*?references public\.job_assignments\(application_id\)/i);
  assert.match(generic, /create policy reviews_insert_participant[\s\S]*?assignment\.application_id = reviews\.application_id[\s\S]*?assignment\.status = 'completed'/i);
  assert.match(generic, /relkind in \('r', 'p'\)[\s\S]*?leave the production policy intact[\s\S]*?return;[\s\S]*?drop policy if exists reviews_insert_participant/i);
  assert.match(generic, /assignment\.teen_user_id = reviews\.reviewer_id[\s\S]*?assignment\.adult_user_id = reviews\.subject_id/i);
  assert.match(generic, /where application_id = p_application_id and reviewer_id = v_user/i);
  assert.match(generic, /insert into public\.reviews \(application_id, job_id, reviewer_id, subject_id, rating\)/i);
  assert.match(generic, /replayed', true/i);
  assert.match(generic, /revoke all on function public\.submit_review_v1\(uuid, integer\)\s+from public, anon/i);
  assert.match(generic, /grant execute on function public\.submit_review_v1\(uuid, integer\)\s+to authenticated/i);
  assert.match(generic, /notify pgrst, 'reload schema'/i);
});

test("review RPC argument names and return contract match production source", () => {
  const source = production.slice(production.indexOf("create or replace function public.submit_review_v1"));
  const contract = (sql) => sql.match(/create or replace function public\.submit_review_v1\(\s*p_application_id uuid,\s*p_rating integer\s*\)[\s\S]*?returns jsonb/i)?.[0];
  assert.ok(contract(source), "production-baseline review RPC contract not found");
  assert.ok(contract(generic), "generic-chain review RPC contract not found");
  for (const token of ["p_application_id uuid", "p_rating integer", "returns jsonb"]) {
    assert.ok(contract(generic).toLowerCase().includes(token), `missing ${token}`);
  }
});
