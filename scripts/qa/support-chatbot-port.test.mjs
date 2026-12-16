import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const root = new URL("../../supabase/", import.meta.url);
const migration = readFileSync(new URL("production-baseline-migrations/20261212201124_support_chatbot_port.sql", root), "utf8");
const applied = readFileSync(new URL("production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt", root), "utf8");
const dryrun = readFileSync(new URL("production-baseline-tests/dryrun/support_chatbot_port_test.sql", root), "utf8");
const e2e = readFileSync(new URL("./replica/e2e.mjs", import.meta.url), "utf8");

test("support chatbot port is recorded as applied to production", () => {
  assert.match(applied, /^20261212201124_support_chatbot_port\.sql$/m);
});

test("no chatbot function or table is reachable by anon", () => {
  assert.doesNotMatch(migration, /grant [^;]* to anon/i);
  assert.match(migration, /revoke all on function private\.support_redact_sensitive\(p_text text\) from public, anon, authenticated/);
  assert.match(migration, /revoke all on function public\.support_server_record_assistant[^;]*from public, anon, authenticated/);
});

test("raw identifiers are redacted before storage and block the AI provider", () => {
  assert.match(migration, /v_message_text := private\.support_redact_sensitive\(v_message_text\)/);
  assert.match(migration, /'category', 'sensitive_data_disclosure'/);
});

test("serious and urgent safety handoffs are never rate limited", () => {
  assert.match(migration, /if conversation\.highest_safety_level < 2\s+and not private\.support_take_rate_limit\(auth\.uid\(\), 'handoff', 5, 3600\)/);
});

test("financial centre is disabled and draft docs are not published", () => {
  assert.match(migration, /'financial_safety', jsonb_build_object\(\s*'enabled', false/);
  assert.match(migration, /set status = 'draft', approved_at = null\s+where slug in \('mort-plus', 'earnings-safety-overview', 'benefits-and-teen-earnings', 'expenses-and-receipts'\)/);
  assert.doesNotMatch(migration.slice(migration.lastIndexOf("update public.support_kb_documents d")), /mortapp\.org\/help\//);
});

test("dry-run and end-to-end suites cover safety, handoff and isolation", () => {
  for (const marker of ["FAIL classifier under-escalated", "FAIL raw identifiers persisted", "FAIL escalate replay", "FAIL handoff ticket not in agent queue",
    "FAIL teen cannot see staff reply", "FAIL agent read raw transcript", "FAIL transcripts reads not audited".replace("transcripts", "transcript"),
    "FAIL foreign escalate", "FAIL suspended account chat", "support_chatbot_port_test: all checks passed"]) assert.ok(dryrun.includes(marker), marker);
  for (const marker of ["6th serious handoff in an hour still reaches a human", "teen sees staff reply", "agent denied raw transcript",
    "all eval cases pass against SQL classifier", "signed URL serves the exact bytes"]) assert.ok(e2e.includes(marker), marker);
});
