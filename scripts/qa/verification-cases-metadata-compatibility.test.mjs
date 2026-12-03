import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261031234100_restore_verification_cases_metadata_compatibility.sql", import.meta.url),
  "utf8",
);

test("verification cases reproduce the production metadata columns and type constraints", () => {
  for (const column of [
    "id uuid primary key default gen_random_uuid()",
    "user_id uuid not null references public.profiles(id) on delete cascade",
    "verification_type text not null",
    "status public.mort_verification_status not null default 'not_started'",
    "provider_reference text",
    "evidence_path text",
    "reviewer_id uuid references public.profiles(id) on delete set null",
    "applicant_message text",
  ]) assert.ok(migration.includes(column), "missing column/definition " + column);
  assert.match(migration, /'age'[\s\S]*?'identity'[\s\S]*?'guardian_consent'[\s\S]*?'school_email'[\s\S]*?'school_id'[\s\S]*?'business'/i);
  assert.match(migration, /char_length\(applicant_message\) <= 500/i);
  assert.match(migration, /idx_verification_reviewer/i);
  assert.match(migration, /idx_verification_user/i);
});

test("verification case access is owner-scoped, staff-scoped, and forced through RLS", () => {
  assert.match(migration, /alter table public\.verification_cases enable row level security/i);
  assert.match(migration, /alter table public\.verification_cases force row level security/i);
  assert.match(migration, /revoke all on table public\.verification_cases\s+from public, anon, authenticated, service_role/i);
  assert.match(migration, /grant select, insert on table public\.verification_cases to authenticated/i);
  assert.match(migration, /grant all on table public\.verification_cases to service_role/i);
  assert.match(migration, /create policy verification_insert_owner[\s\S]*?user_id = \(select auth\.uid\(\)\)[\s\S]*?status = 'not_started'::public\.mort_verification_status[\s\S]*?reviewer_id is null[\s\S]*?reviewed_at is null/i);
  assert.match(migration, /create policy verification_select_owner_or_staff[\s\S]*?user_id = \(select auth\.uid\(\)\)[\s\S]*?private\.has_staff_role\(\s*array\['admin', 'moderator'\]::public\.mort_role\[\]\s*\)/i);
  assert.doesNotMatch(migration, /insert into public\.verification_cases/i);
  assert.doesNotMatch(migration, /storage\.objects/i);
});
