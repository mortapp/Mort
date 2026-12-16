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
const eligibilityGenericPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261204020000_harden_verification_evidence_account_eligibility.sql',
  import.meta.url,
));
const eligibilityBaselinePath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261204020000_harden_verification_evidence_account_eligibility.sql',
  import.meta.url,
));
const statusGenericPath = fileURLToPath(new URL(
  '../../supabase/migrations/20261204030000_publish_effective_verification_intake_status.sql',
  import.meta.url,
));
const statusBaselinePath = fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/20261204030000_publish_effective_verification_intake_status.sql',
  import.meta.url,
));
const mobileRepositoryPath = fileURLToPath(new URL(
  '../../flutter_mort/lib/data/repositories/mission_pilot_repository.dart',
  import.meta.url,
));
const generic = readFileSync(genericPath, 'utf8');
const baseline = readFileSync(baselinePath, 'utf8');
const eligibilityGeneric = readFileSync(eligibilityGenericPath, 'utf8');
const eligibilityBaseline = readFileSync(eligibilityBaselinePath, 'utf8');
const statusGeneric = readFileSync(statusGenericPath, 'utf8');
const statusBaseline = readFileSync(statusBaselinePath, 'utf8');
const mobileRepository = readFileSync(mobileRepositoryPath, 'utf8');
const appliedLedger = readFileSync(fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt',
  import.meta.url,
)), 'utf8');
const resolvedLedger = readFileSync(
  new URL('../../supabase/production-baseline-migrations/RESOLVED_FROM_PENDING_2026-12-12.md', import.meta.url),
  'utf8',
);
const pendingLedger = readFileSync(fileURLToPath(new URL(
  '../../supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt',
  import.meta.url,
)), 'utf8');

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

test('the applied Storage gate is restrictive and caller-folder scoped', () => {
  assert.match(
    generic,
    /create policy mort_verification_evidence_intake_gate\s+on storage\.objects\s+as restrictive\s+for insert\s+to authenticated/i,
  );
  assert.match(generic, /name ~ \(/i);
  assert.match(generic, /select auth\.uid\(\)/i);
});

test('forward eligibility hardening uses a narrow definer helper for private auth data', () => {
  assert.equal(eligibilityGeneric, eligibilityBaseline);
  assert.match(
    eligibilityGeneric,
    /create or replace function private\.can_collect_my_verification_evidence\(\)[\s\S]*?security definer\s+set search_path = ''/i,
  );
  assert.match(eligibilityGeneric, /profile\.role::text = 'teen'/i);
  assert.match(eligibilityGeneric, /profile\.role::text in \('adult', 'guardian'\)/i);
  assert.match(eligibilityGeneric, /profile\.account_status::text in \('pending', 'active'\)/i);
  assert.match(eligibilityGeneric, /profile\.date_of_birth is not null/i);
  assert.match(eligibilityGeneric, /extract\(year from age\(current_date, profile\.date_of_birth\)\) between 13 and 17/i);
  assert.match(eligibilityGeneric, /extract\(year from age\(current_date, profile\.date_of_birth\)\) >= 18/i);
  assert.match(eligibilityGeneric, /account\.email_confirmed_at is not null/i);
  assert.match(eligibilityGeneric, /control\.verification_intake_approved/i);
  assert.match(eligibilityGeneric, /revoke all on function private\.can_collect_my_verification_evidence\(\)\s+from public, anon/i);
  assert.match(eligibilityGeneric, /grant execute on function private\.can_collect_my_verification_evidence\(\)\s+to authenticated/i);
  assert.match(eligibilityGeneric, /as restrictive\s+for insert\s+to authenticated/i);
  assert.match(eligibilityGeneric, /\(select private\.can_collect_my_verification_evidence\(\)\)/i);
  assert.doesNotMatch(eligibilityGeneric, /with check \([\s\S]*?join auth\.users/i);
});

test('migration preserves live release status RPC bodies', () => {
  assert.doesNotMatch(generic, /create or replace function public\.get_release_mode_status/i);
  assert.doesNotMatch(generic, /create or replace function public\.get_runtime_feature_status/i);
});


test('owner-applied verification close is recorded as applied, not pending', () => {
  assert.match(appliedLedger, /20261204003000_close_verification_intake_until_second_approval\.sql/);
  assert.doesNotMatch(pendingLedger, /20261204003000_close_verification_intake_until_second_approval\.sql/);
  // Applied 2026-12-12 as 20261212143407.
  assert.doesNotMatch(pendingLedger, /20261204020000_harden_verification_evidence_account_eligibility\.sql/);
  assert.match(resolvedLedger, /20261204020000_harden_verification_evidence_account_eligibility\.sql` \| applied 20261212143407/);
  assert.match(appliedLedger, /20261212143407_/);
  assert.doesNotMatch(pendingLedger, /20261122153000_guard_verification_document_intake\.sql/);
});


test('effective verification status RPC is invoker-only and false by default', () => {
  assert.equal(statusGeneric, statusBaseline);
  assert.match(statusGeneric, /create or replace function public\.get_verification_intake_status_v1\(\)/i);
  assert.match(statusGeneric, /security invoker\s+set search_path = ''/i);
  assert.match(statusGeneric, /control\.real_document_collection/i);
  assert.match(statusGeneric, /control\.verification_intake_approved/i);
  assert.match(statusGeneric, /not coalesce\(control\.maintenance_mode, true\)/i);
  assert.match(statusGeneric, /coalesce\(control\.real_document_collection, false\)/i);
  assert.match(statusGeneric, /coalesce\(control\.verification_intake_approved, false\)/i);
  assert.match(statusGeneric, /'document_collection_enabled', false/i);
  assert.match(
    statusGeneric,
    /revoke all on function public\.get_verification_intake_status_v1\(\)\s+from public, anon/i,
  );
  assert.match(
    statusGeneric,
    /grant execute on function public\.get_verification_intake_status_v1\(\)\s+to authenticated/i,
  );
});

test('mobile runtime state fails closed when effective intake RPC is absent or not approved', () => {
  assert.match(mobileRepository, /client\.rpc\('get_verification_intake_status_v1'\)/);
  assert.match(mobileRepository, /'verification_intake_approved': false/);
  assert.match(mobileRepository, /'document_collection_enabled': false/);
  assert.match(
    mobileRepository,
    /intakeStatus\['verification_intake_approved'\] == true\s*&&\s*intakeStatus\['document_collection_enabled'\] == true/,
  );
});
