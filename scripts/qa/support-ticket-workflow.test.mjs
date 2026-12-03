import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migrationPath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261203233000_support_ticket_workflow.sql',
  import.meta.url,
));
const migration = readFileSync(migrationPath, 'utf8');

test('support tickets and messages are private, owner-scoped tables', () => {
  assert.match(migration, /create table public\.support_tickets/i);
  assert.match(migration, /requester_id uuid not null references auth\.users\(id\)/i);
  assert.match(migration, /create table public\.support_ticket_messages/i);
  assert.match(migration, /is_internal boolean not null default false/i);
  assert.match(migration, /alter table public\.support_tickets enable row level security/i);
  assert.match(migration, /alter table public\.support_ticket_messages enable row level security/i);
  assert.match(migration, /requester_id = \(select auth\.uid\(\)\)/i);
});

test('clients receive read-only table access and internal notes stay staff-only', () => {
  assert.match(migration, /revoke all on table public\.support_tickets from anon, authenticated/i);
  assert.match(migration, /revoke all on table public\.support_ticket_messages from anon, authenticated/i);
  assert.match(migration, /grant select on table public\.support_tickets to authenticated/i);
  assert.match(migration, /grant select on table public\.support_ticket_messages to authenticated/i);
  assert.match(migration, /not support_ticket_messages\.is_internal/i);
  assert.match(migration, /private\.has_staff_role\(array\['admin', 'moderator'\]::public\.mort_role\[\]\)/i);
  assert.doesNotMatch(migration, /storage\.objects/i);
});

test('ticket creation is caller-bound, validated, and rate-limited', () => {
  assert.match(migration, /v_user uuid := auth\.uid\(\)/i);
  assert.match(migration, /p\.account_status in \('active', 'pending'\)/i);
  assert.match(migration, /pg_advisory_xact_lock\(hashtextextended\(v_user::text, 0\)\)/i);
  assert.match(migration, /v_recent_count >= 5/i);
  assert.match(migration, /interval '24 hours'/i);
  assert.match(migration, /insert into public\.support_tickets \(requester_id, subject, category, description\)/i);
});

test('requester replies cannot cross ticket ownership or reopen a closed ticket', () => {
  assert.match(migration, /t\.requester_id = v_user/i);
  assert.match(migration, /v_ticket\.status in \('resolved', 'closed'\)/i);
  assert.match(migration, /insert into public\.support_ticket_messages \(ticket_id, sender_id, body, is_internal\)/i);
});

test('staff updates require an active staff role and create audit records', () => {
  assert.match(migration, /private\.has_staff_role\(array\['admin', 'moderator'\]::public\.mort_role\[\]\)/i);
  assert.match(migration, /p_status not in \('open', 'in_progress', 'waiting_on_user', 'resolved', 'closed'\)/i);
  assert.match(migration, /p_priority not in \('low', 'normal', 'high', 'urgent'\)/i);
  assert.match(migration, /insert into public\.admin_audit_log/i);
  assert.match(migration, /'support_ticket_review_updated'/i);
});

test('PostgREST wrappers are invoker-only and authenticated-only', () => {
  for (const name of ['create_my_support_ticket_v1', 'reply_my_support_ticket_v1', 'admin_update_support_ticket_v1']) {
    assert.match(migration, new RegExp(`create or replace function public\\.${name}`, 'i'));
    assert.match(migration, new RegExp(`revoke all on function public\\.${name}\\(`, 'i'));
    assert.match(migration, new RegExp(`grant execute on function public\\.${name}`, 'i'));
  }
  assert.match(migration, /security invoker/i);
});
