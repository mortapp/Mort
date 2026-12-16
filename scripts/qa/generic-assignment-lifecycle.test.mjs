import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const sql = readFileSync(new URL(
  "../../supabase/migrations/20261214160000_sync_generic_job_assignments.sql",
  import.meta.url,
), "utf8");

test("generic application transitions materialize and advance the authoritative assignment", () => {
  assert.match(sql, /after update of status on public\.applications/i);
  assert.match(sql, /new\.status::text not in \('accepted', 'in_progress', 'completed'\)/i);
  assert.match(sql, /new\.id, new\.teen_id, v_job\.poster_id, v_pay_amount/i);
  assert.match(sql, /on conflict \(application_id\) do update/i);
  assert.match(sql, /where public\.job_assignments\.job_id = excluded\.job_id/i);
  assert.match(sql, /status in \('accepted', 'in_progress'\)/i);
  assert.match(sql, /assignment_state_conflict/i);
  assert.match(sql, /security definer\s+set search_path = ''/i);
  assert.match(sql, /revoke all on function private\.sync_assignment_from_application\(\)\s+from public, anon, authenticated/i);
});

test("assignment sync fails closed for missing jobs and invalid compensation", () => {
  assert.match(sql, /if not found then\s+raise exception 'assignment_job_not_found'/i);
  assert.match(sql, /to_jsonb\(v_job\)->>'pay_amount'/i);
  assert.match(sql, /to_jsonb\(v_job\)->>'pay_amount_cents'[\s\S]*?\/ 100/i);
  assert.match(sql, /v_pay_amount is null or v_pay_amount <= 0/i);
  assert.match(sql, /raise exception 'assignment_amount_invalid'/i);
});

test("guardian-required acceptance reads compensation across production and generic job schemas", () => {
  const migration = readFileSync(new URL(
    "../../supabase/migrations/20261101013000_require_active_guardian_for_job_approval.sql",
    import.meta.url,
  ), "utf8");
  assert.match(migration, /to_jsonb\(v_job\)->>'pay_amount'/i);
  assert.match(migration, /to_jsonb\(v_job\)->>'pay_amount_cents'[\s\S]*?\/ 100/i);
  assert.doesNotMatch(migration, /v_job\.pay_amount\b/i);
});
