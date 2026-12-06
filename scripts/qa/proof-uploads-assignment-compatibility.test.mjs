import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261031234800_proof_uploads_assignment_compatibility.sql", import.meta.url),
  "utf8",
);

test("proof uploads gain an assignment relationship without weakening existing production columns", () => {
  assert.match(migration, /add column if not exists assignment_id uuid/i);
  assert.match(migration, /where proof\.assignment_id is null/i);
  assert.match(migration, /proof\.application_id = assignment\.application_id/i);
  assert.match(
    migration,
    /foreign key \(assignment_id\)\s+references public\.job_assignments\(id\)\s+on delete restrict/i,
  );
  assert.match(migration, /proof_uploads_assignment_status_idx/i);
  assert.doesNotMatch(migration, /drop column|drop constraint|alter column assignment_id drop not null/i);
});
