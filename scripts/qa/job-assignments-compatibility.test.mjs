import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261031234600_restore_job_assignments_compatibility.sql", import.meta.url),
  "utf8",
);

test("assignment compatibility restores the live production columns and lifecycle checks", () => {
  for (const column of [
    "job_id uuid not null",
    "application_id uuid not null",
    "teen_user_id uuid not null",
    "adult_user_id uuid not null",
    "status text not null default 'accepted'",
    "agreed_amount numeric(10,2) not null",
    "completed_by_teen_at timestamptz",
    "completed_by_adult_at timestamptz",
  ]) assert.ok(migration.includes(column), "missing " + column);
  assert.match(migration, /agreed_amount > 0/i);
  assert.match(migration, /'awaiting_confirmation'/i);
});

test("application foreign key uses the physical production table or local compatibility view backing table", () => {
  assert.match(migration, /v_application_kind = 'r' or v_application_kind = 'p'/i);
  assert.match(migration, /v_application_relation := 'public\.job_applications'/i);
  assert.match(migration, /v_application_relation := 'public\.applications'/i);
  assert.match(migration, /foreign key \(application_id\) references %s\(id\) on delete restrict/i);
});

test("assignment table restores production RLS, uniqueness, participant reads, and server-only writes", () => {
  assert.match(migration, /foreign key \(job_id\) references public\.jobs\(id\) on delete restrict/i);
  assert.match(migration, /foreign key \(teen_user_id\) references public\.profiles\(id\) on delete restrict/i);
  assert.match(migration, /foreign key \(adult_user_id\) references public\.profiles\(id\) on delete restrict/i);
  assert.match(migration, /unique index if not exists job_assignments_application_id_key/i);
  assert.match(migration, /unique index if not exists job_assignments_job_id_key/i);
  assert.match(migration, /alter table public\.job_assignments enable row level security/i);
  assert.match(migration, /alter table public\.job_assignments force row level security/i);
  assert.match(migration, /revoke all on table public\.job_assignments from public, anon, authenticated, service_role/i);
  assert.match(migration, /grant select on table public\.job_assignments to authenticated/i);
  assert.match(migration, /grant all on table public\.job_assignments to service_role/i);
  assert.match(migration, /teen_user_id = \(select auth\.uid\(\)\)[\s\S]*?adult_user_id = \(select auth\.uid\(\)\)/i);
});


test("staff assignment reads are restored only after the active staff helper exists", () => {
  const staffPolicy = readFileSync(
    new URL("../../supabase/migrations/20261114169901_job_assignments_staff_read_policy.sql", import.meta.url),
    "utf8",
  );
  assert.match(staffPolicy, /private\.has_staff_role\(\s*array\['admin', 'moderator'\]::public\.mort_role\[\]\s*\)/i);
  assert.match(staffPolicy, /drop policy if exists assignments_select_parties/i);
  assert.match(staffPolicy, /create policy assignments_select_parties/i);
});
