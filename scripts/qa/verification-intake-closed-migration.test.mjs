import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const genericPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261204003000_close_verification_intake_until_second_approval.sql',
  import.meta.url,
));
const baselinePath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261204003000_close_verification_intake_until_second_approval.sql',
  import.meta.url,
));
const generic = readFileSync(genericPath, 'utf8');
const baseline = readFileSync(baselinePath, 'utf8');

test('generic and production-baseline verification intake migrations are identical', () => {
  assert.equal(generic, baseline);
});

test('new evidence-bearing verification cases are denied until the second approval', () => {
  assert.match(generic, /verification_intake_approved boolean not null default false/i);
  assert.match(generic, /create or replace function private\.reject_unapproved_verification_evidence\(\)/i);
  assert.match(generic, /security definer\s+set search_path = ''/i);
  assert.match(
    generic,
    /control\.real_document_collection\s+and control\.verification_intake_approved\s+and not control\.maintenance_mode/i,
  );
  assert.match(generic, /raise exception 'document_collection_unavailable'\s+using errcode = '42501'/i);
  assert.match(
    generic,
    /create trigger verification_cases_intake_gate\s+before insert on public\.verification_cases/i,
  );
});

test('Storage gate is restrictive, caller-owned, age-eligible and email-confirmed', () => {
  assert.match(
    generic,
    /create policy mort_verification_evidence_intake_gate on storage\.objects\s+as restrictive\s+for insert\s+to authenticated/i,
  );
  assert.match(generic, /profile\.account_status in \('pending', 'active'\)/i);
  assert.match(generic, /profile\.date_of_birth is not null/i);
  assert.match(generic, /extract\(year from age\(current_date, profile\.date_of_birth\)\) >= 13/i);
  assert.match(generic, /account\.email_confirmed_at is not null/i);
  assert.match(generic, /name ~ \(/i);
  assert.match(generic, /select auth\.uid\(\)/i);
});

test('migration preserves live release status RPC bodies', () => {
  assert.doesNotMatch(generic, /create or replace function public\.get_release_mode_status/i);
  assert.doesNotMatch(generic, /create or replace function public\.get_runtime_feature_status/i);
});
