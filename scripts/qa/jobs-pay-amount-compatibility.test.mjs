import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const migration = readFileSync(
  new URL('../../supabase/migrations/20261216161627_restore_jobs_pay_amount_compatibility.sql', import.meta.url),
  'utf8',
);

test('generic jobs expose production pay_amount from cents without changing production schema', () => {
  assert.match(migration, /alter table public\.jobs[\s\S]*?add column if not exists pay_amount numeric\(10,2\)/i);
  assert.match(migration, /generated always as \(\(pay_amount_cents::numeric \/ 100\)::numeric\(10,2\)\) stored/i);
  assert.doesNotMatch(migration, /update public\.jobs\s+set pay_amount/i);
  assert.doesNotMatch(migration, /drop column|drop constraint|disable trigger/i);
});
