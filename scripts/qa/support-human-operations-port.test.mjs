import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const root = new URL("../../supabase/", import.meta.url);
const migration = readFileSync(
  new URL("production-baseline-migrations/20261212150316_support_human_operations_port.sql", root),
  "utf8",
);
const applied = readFileSync(new URL("production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt", root), "utf8");
const dryrun = readFileSync(new URL("production-baseline-tests/dryrun/support_port_test.sql", root), "utf8");

test("support human-operations port is recorded as applied to production", () => {
  assert.match(applied, /^20261212150316_support_human_operations_port\.sql$/m);
});

test("support staff authority comes from private.user_roles and expiring assignments, never profiles.role", () => {
  const helper = migration.match(/create or replace function private\.has_support_role[\s\S]*?\n\$\$;/i)?.[0] ?? "";
  assert.match(helper, /private\.user_roles/);
  assert.match(helper, /revoked_at is null/);
  assert.match(helper, /expires_at > now\(\)/);
  assert.doesNotMatch(helper, /profile\.role|profiles\.role/);
  assert.match(helper, /account_status = 'active'/);
  assert.match(migration, /constraint support_staff_not_self_assigned check \(assigned_by <> user_id\)/);
});

test("support subjects are consistency-checked before linking", () => {
  const link = migration.match(/create or replace function private\.can_link_support_subject[\s\S]*?\n\$\$;/i)?.[0] ?? "";
  for (const table of ["public.jobs", "public.job_applications", "public.job_contracts", "public.disputes"]) {
    assert.ok(link.includes(table), `can_link_support_subject must check ${table}`);
  }
});

test("support tables are RLS-forced and not directly writable by clients", () => {
  assert.match(migration, /alter table public\.support_tickets force row level security/);
  assert.match(migration, /grant select on public\.support_tickets, public\.support_ticket_messages, public\.support_evidence_attachments to authenticated;/);
  assert.doesNotMatch(migration, /grant (insert|update|delete|all)[^;]*public\.support_[a-z_]+[^;]*to authenticated/i);
  assert.doesNotMatch(migration, /to anon/i);
});

test("policy helpers exposed to authenticated are bound to auth.uid()", () => {
  for (const fn of ["support_rls_can_read_ticket", "support_rls_staff_can_handle_ticket", "support_rls_can_read_evidence"]) {
    const body = migration.match(new RegExp(`create or replace function private\\.${fn}[\\s\\S]*?\\$\\$;`))?.[0] ?? "";
    assert.match(body, /auth\.uid\(\)/, fn);
  }
  assert.match(migration, /revoke all on function private\.can_access_support_ticket\(uuid, uuid\) from public, anon, authenticated/);
});

test("evidence access and audit records are append-only and staff conflicts are blocked", () => {
  assert.match(migration, /support_audit_append_only/);
  assert.match(migration, /'signed_url_created'/);
  assert.match(migration, /staff_conflict_of_interest/);
  assert.match(migration, /dispute_evidence_hold_required/);
});

test("dry-run suite covers idempotency, privacy, context binding, staff and evidence", () => {
  for (const marker of [
    "request_payload_mismatch",
    "FAIL other sees ticket",
    "FAIL job/app mismatch",
    "FAIL foreign dispute",
    "FAIL internal note leaked in thread",
    "FAIL own ticket claim",
    "FAIL profile-admin queue",
    "FAIL url access not logged",
    "FAIL rate limit",
    "SUPPORT_PORT_TESTS_PASS",
  ]) {
    assert.ok(dryrun.includes(marker), marker);
  }
});
