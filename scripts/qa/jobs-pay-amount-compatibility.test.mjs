import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const migration = readFileSync(
  new URL('../../supabase/migrations/20261216161627_restore_jobs_pay_amount_compatibility.sql', import.meta.url),
  'utf8',
);
const feedMigration = readFileSync(
  new URL('../../supabase/migrations/20261216184008_restore_marketplace_region_and_pay_type_compatibility.sql', import.meta.url),
  'utf8',
);

test('generic jobs expose production pay_amount from cents without changing production schema', () => {
  assert.match(migration, /alter table public\.jobs[\s\S]*?add column if not exists pay_amount numeric\(10,2\)/i);
  assert.match(migration, /generated always as \(\(pay_amount_cents::numeric \/ 100\)::numeric\(10,2\)\) stored/i);
  assert.doesNotMatch(migration, /update public\.jobs\s+set pay_amount/i);
  assert.doesNotMatch(migration, /drop column|drop constraint|disable trigger/i);
});

test('generic marketplace feed columns derive from current generic job fields', () => {
  assert.match(feedMigration, /add column if not exists region text\s+generated always as \(state::text\) stored/i);
  assert.match(feedMigration, /add column if not exists pay_type text\s+generated always as \(payment_type::text\) stored/i);
  assert.match(feedMigration, /add column if not exists remote_allowed boolean\s+generated always as \(false\) stored/i);
  assert.doesNotMatch(feedMigration, /update public\.jobs|disable trigger|drop column/i);
});
