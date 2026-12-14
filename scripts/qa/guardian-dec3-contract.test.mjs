import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const baseline = path.join(root, 'supabase/production-baseline-migrations');
const generic = path.join(root, 'supabase/migrations');
const helperFile = '20261203142300_restore_guardian_eligibility_helper_source_parity.sql';
const guardianFile = '20261203142405_guardian_optionality_unlink_legacy_consent.sql';
const probesFile = '20261203143819_fk_indexes_and_guardian_probe_grants.sql';
const staffFile = '20261203150000_harden_staff_role_active_status.sql';
const helper = fs.readFileSync(path.join(baseline, helperFile), 'utf8');
const guardian = fs.readFileSync(path.join(baseline, guardianFile), 'utf8');
const probes = fs.readFileSync(path.join(baseline, probesFile), 'utf8');
const staff = fs.readFileSync(path.join(baseline, staffFile), 'utf8');
const verificationEvidence = fs.readFileSync(
  path.join(baseline, '20261204020000_harden_verification_evidence_account_eligibility.sql'),
  'utf8',
);
const applied = fs.readFileSync(path.join(baseline, 'APPLIED_PRODUCTION_MIGRATIONS.txt'), 'utf8');
const pending = fs.readFileSync(path.join(baseline, 'PENDING_PRODUCTION_APPROVAL.txt'), 'utf8');
const guardianPolicy = fs.readFileSync(path.join(root, 'docs/architecture/GUARDIAN_MODE_REQUIRED_DECISION_2026-12-03.md'), 'utf8');
const jobApproval = fs.readFileSync(path.join(generic, '20261101013000_require_active_guardian_for_job_approval.sql'), 'utf8');
const guardianAccess = fs.readFileSync(path.join(generic, '20261101004500_require_active_guardian_for_teen_access.sql'), 'utf8');

test('production-only Guardian migrations stay out of the generic chain while staff hardening is shared', () => {
  for (const file of [helperFile, guardianFile, probesFile]) {
    assert.equal(fs.existsSync(path.join(generic, file)), false, file + ' must stay in production-baseline chain');
  }
  assert.equal(
    fs.existsSync(path.join(generic, staffFile)),
    true,
    'the blocked-until staff-role migration must also be present in the generic clean-reset chain',
  );
  assert.equal(
    fs.readFileSync(path.join(generic, staffFile), 'utf8'),
    staff,
    'generic and production-baseline staff migration sources must remain identical',
  );
});

test('applied production guardian migrations are replayed in the production replica', () => {
  assert.match(applied, /20261203142300_restore_guardian_eligibility_helper_source_parity\.sql/);
  assert.match(applied, /20261203142405_guardian_optionality_unlink_legacy_consent\.sql/);
  assert.match(applied, /20261203143819_fk_indexes_and_guardian_probe_grants\.sql/);
});

test('legacy guardian consent and private probe helpers remain client-inaccessible', () => {
  assert.match(
    guardian,
    /revoke all on function public\.mort_set_guardian_consent\(uuid, boolean\) from public, anon, authenticated, service_role/,
  );
  assert.match(probes, /revoke all on function private\.is_guardian_paused\(uuid\) from public, anon, authenticated/);
  assert.match(probes, /revoke all on function private\.is_fully_consented_guardian\(uuid\) from public, anon, authenticated/);
  assert.match(helper, /create or replace function private\.is_eligible_guardian_of\(p_guardian uuid, p_teen uuid\)/);
  assert.match(helper, /set search_path to ''/);
  assert.match(helper, /revoke all on function private\.is_eligible_guardian_of\(uuid, uuid\)\s+from public, anon, authenticated, service_role/);
  assert.match(guardian, /private\.is_eligible_guardian_of/);
});

test('staff helper requires active and unblocked status with explicit authenticated RLS execution', () => {
  assert.match(staff, /add column if not exists blocked_until timestamptz/);
  assert.match(staff, /profile\.account_status = 'active'/);
  assert.match(staff, /profile\.blocked_until\s+is null\s+or profile\.blocked_until\s+< now\(\)/);
  assert.match(staff, /set search_path = ''/);
  assert.match(staff, /revoke all on function private\.has_staff_role\(public\.mort_role\[\]\)\s+from public, anon, authenticated/);
  assert.match(staff, /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\)\s+to authenticated/);
  assert.match(applied, /20261203150000_harden_staff_role_active_status\.sql/);
  // Resolved 2026-12-12: live ACL already grants authenticated and denies anon.
  assert.doesNotMatch(pending, /20261204010000_restore_authenticated_staff_role_helper_execute\.sql/);
});


test('account-deletion policy consolidation tolerates older production-replica snapshots', () => {
  const block = guardian.match(
    /do \$migration\$[\s\S]*?create policy account_deletion_select_self_or_staff[\s\S]*?\$migration\$;/,
  );
  assert.ok(block, 'account-deletion policy changes must be guarded in a DO block');
  assert.match(block[0], /to_regclass\('public\.account_deletion_requests'\) is not null/);
  assert.match(block[0], /information_schema\.columns/);
  assert.match(block[0], /column_name = 'user_id'/);
  assert.match(block[0], /execute \$policy\$/);
  const unguardedGuardianDdl = guardian.replace(/execute \$policy\$[\s\S]*?\$policy\$/g, '');
  assert.doesNotMatch(
    unguardedGuardianDdl,
    /create policy account_deletion_select_self_or_staff/,
    'account-deletion policy DDL must not also appear unguarded',
  );
});


test('trusted-contact FK index is conditional on the table and column existing', () => {
  const block = probes.match(
    /do \$migration\$[\s\S]*?teen_trusted_contacts_contact_user_id_idx[\s\S]*?\$migration\$;/,
  );
  assert.ok(block, 'trusted-contact index must be guarded for older replica baselines');
  assert.match(block[0], /to_regclass\('private\.teen_trusted_contacts'\) is not null/);
  assert.match(block[0], /information_schema\.columns/);
  assert.match(block[0], /column_name = 'contact_user_id'/);
  assert.match(block[0], /execute 'create index if not exists teen_trusted_contacts_contact_user_id_idx/);
  const unguardedProbeDdl = probes.replace(
    /execute 'create index if not exists teen_trusted_contacts_contact_user_id_idx[^']*'/g,
    '',
  );
  assert.doesNotMatch(
    unguardedProbeDdl,
    /create index if not exists teen_trusted_contacts_contact_user_id_idx\s+on private\.teen_trusted_contacts/,
    'no unconditional trusted-contact index may remain',
  );
});


test('replica parity restores the complete Guardian eligibility helper surface', () => {
  assert.match(helper, /create or replace function private\.is_eligible_guardian_of\(p_guardian uuid, p_teen uuid\)/);
  assert.match(helper, /create or replace function private\.teen_blocked_pending_guardian\(p_teen uuid\)/);
  assert.match(helper, /private\.guardian_reconsent_required/);
  assert.match(helper, /revoke all on function private\.teen_blocked_pending_guardian\(uuid\)/);
});

test('Guardian unlink uses an unambiguous notification alias', () => {
  const unlink = guardian.match(
    /create or replace function public\.unlink_guardian\(p_link_id uuid\)[\s\S]*?\$fn\$;/,
  );
  assert.ok(unlink, 'unlink_guardian must be present');
  assert.match(unlink[0], /update public\.notifications\s+set/);
  assert.match(unlink[0], /where user_id = \$1/);
  assert.match(unlink[0], /notification_type = 'safety_ping'/);
  assert.doesNotMatch(unlink[0], /where user_id = guardian_id/);
});

test('replica acceptance exercises supported profile and Guardian interfaces', () => {
  const journeys = fs.readFileSync(path.join(root, 'scripts/qa/replica/journeys.mjs'), 'utf8');
  const authz = fs.readFileSync(path.join(root, 'scripts/qa/replica/authz.mjs'), 'utf8');
  assert.match(journeys, /select id, role::text as role, account_status::text as account_status from public\.profiles/);
  assert.match(authz, /get_linked_teen_profile_v1/);
  assert.match(authz, /active moderator can read another user profile through staff RLS/);
  assert.match(authz, /suspended moderator cannot read another user profile through staff RLS/);
});


test('production replica restores the private Guardian re-consent state table without opening client access', () => {
  assert.match(
    helper,
    /create table if not exists private\.guardian_reconsent_required[\s\S]*?cleared_at timestamptz/,
  );
  assert.match(helper, /alter table private\.guardian_reconsent_required enable row level security/);
  assert.match(helper, /revoke all on table private\.guardian_reconsent_required\s+from public, anon, authenticated, service_role/);
  assert.match(helper, /create policy mort_private_deny_all[\s\S]*?using \(false\)[\s\S]*?with check \(false\)/);
  assert.match(helper, /create or replace function private\.teen_blocked_pending_guardian\(p_teen uuid\)/);
});


test('production Guardian profile access is limited to the scoped RPC', () => {
  assert.match(guardian, /drop policy %I on public\.profiles/);
  assert.match(guardian, /is_fully_consented_guardian/);
  assert.match(guardian, /is_guardian_paused/);
  const projection = guardian.match(
    /create or replace function public\.get_linked_teen_profile_v1\(p_teen_user_id uuid\)[\s\S]*?\$function\$;/,
  );
  assert.ok(projection, 'scoped Guardian profile projection must be defined');
  assert.match(projection[0], /private\.is_eligible_guardian_of\(v_user, p_teen_user_id\)/);
  assert.match(projection[0], /'age_band'/);
  assert.match(projection[0], /'approximate_area'/);
  assert.match(projection[0], /'guardian_paused'/);
  assert.doesNotMatch(projection[0], /'date_of_birth'|'email'|'phone'|'school_id'/);
  assert.match(guardian, /grant execute on function public\.get_linked_teen_profile_v1\(uuid\) to authenticated, service_role/);
});

test('Guardian Mode stays optional; approval is scoped to individual jobs', () => {
  const guardianUi = fs.readFileSync(
    path.join(root, 'flutter_mort/lib/features/guardian/guardian_mode_screens.dart'),
    'utf8',
  );
  assert.match(guardianPolicy, /Status: NOT APPROVED/);
  assert.match(guardianPolicy, /Guardian Mode is optional by default/);
  assert.match(guardianPolicy, /not a requirement for ordinary teen marketplace access/);
  assert.match(guardianPolicy, /Per-job guardian approval is a separate, job-specific requirement/);
  assert.match(guardianUi, /Guardian Mode is optional\. Skipping this will not prevent you from browsing or applying for jobs/);
  assert.match(guardianUi, /Guardian Mode unlinked\. Your account remains active/);
  assert.match(jobApproval, /elsif v_job\.requires_guardian_approval and not v_guardian_linked then/);
  assert.match(jobApproval, /if v_job\.requires_guardian_approval and not exists/);
  assert.match(guardian, /create or replace function public\.unlink_guardian\(p_link_id uuid\)/);
  assert.match(guardian, /set guardian_setup_status = 'not_started'/);
  assert.doesNotMatch(guardian, /set account_status = 'suspended'/);
});


test('Guardian invite RPC returns structured JSONB so failed-attempt rate limits commit', () => {
  const drop = guardianAccess.indexOf('drop function if exists public.accept_guardian_invite(text)');
  const create = guardianAccess.indexOf('CREATE FUNCTION public.accept_guardian_invite(p_invite_code text)');
  assert.ok(drop >= 0, 'the production UUID-returning function must be dropped before changing its return type');
  assert.ok(create > drop, 'the structured JSONB function must be created after the drop');
  const fn = guardianAccess.slice(create);
  assert.match(fn, /RETURNS jsonb/i);
  assert.match(fn, /return jsonb_build_object\([\s\S]{0,200}'guardian_invite_accept_rate_limit_reached'/i);
  assert.match(fn, /return jsonb_build_object\('ok', true, 'link_id', invite\.guardian_link_id\)/i);
  assert.doesNotMatch(fn, /raise exception 'guardian_invite_accept_rate_limit_reached'/i);
  assert.match(
    guardianAccess,
    /revoke all on function public\.accept_guardian_invite\(text\) from public, anon/i,
  );
  assert.match(
    guardianAccess,
    /grant execute on function public\.accept_guardian_invite\(text\) to authenticated, service_role/i,
  );
});


test('Verification evidence intake admits only age-eligible teen, adult, and guardian roles', () => {
  const start = verificationEvidence.indexOf('create or replace function private.can_collect_my_verification_evidence()');
  const end = verificationEvidence.indexOf('$function$;', start);
  assert.ok(start >= 0 && end > start, 'verification evidence eligibility helper must exist');
  const fn = verificationEvidence.slice(start, end);
  assert.match(fn, /profile\.role::text = 'teen'/);
  assert.match(fn, /profile\.role::text in \('adult', 'guardian'\)/);
  assert.match(fn, /extract\(year from age\(current_date, profile\.date_of_birth\)\) >= 18/);
  assert.match(fn, /account\.email_confirmed_at is not null/);
  assert.match(fn, /control\.verification_intake_approved/);
  assert.doesNotMatch(fn, /profile\.role::text in \('teen', 'adult'\)/);
});


test('clean-chain guardian invite enum comparison is cast safely', () => {
  const enumFix = fs.readFileSync(
    path.join(generic, '20261214130000_fix_guardian_invite_enum_status_comparison.sql'),
    'utf8',
  );
  assert.match(guardianAccess, /status = \$2/);
  assert.match(enumFix, /pg_get_functiondef/);
  assert.match(enumFix, /status = \$2/);
  assert.match(enumFix, /status::text = \$2/);
  assert.match(enumFix, /execute replace\(v_definition, v_legacy_probe, v_typed_probe\)/);
});


test('Guardian participant RLS policies do not recurse through profiles visibility', () => {
  const rlsFix = fs.readFileSync(
    path.join(generic, '20261214140000_fix_guardian_connections_rls_profile_cycle.sql'),
    'utf8',
  );
  const helperStart = rlsFix.indexOf(
    'create or replace function private.is_current_active_adult_guardian()',
  );
  const helperEnd = rlsFix.indexOf('$function$;', helperStart);
  assert.ok(helperStart >= 0 && helperEnd > helperStart, 'caller-scoped guardian predicate must exist');
  const helperFn = rlsFix.slice(helperStart, helperEnd);
  assert.match(helperFn, /stable\s+security definer/i);
  assert.match(helperFn, /set search_path = ''/i);
  assert.match(helperFn, /profile\.id = \(select auth\.uid\(\)\)/i);
  assert.match(helperFn, /profile\.role::text = 'guardian'/i);
  assert.match(helperFn, /profile\.account_status::text = 'active'/i);
  assert.match(rlsFix, /guardian_connections_select_participants_or_staff/);
  assert.match(rlsFix, /teen_id = \(select auth\.uid\(\)\)/);
  assert.match(rlsFix, /guardian_id = \(select auth\.uid\(\)\)/);
  assert.match(rlsFix, /teen_user_id = \(select auth\.uid\(\)\)/);
  assert.match(rlsFix, /guardian_user_id = \(select auth\.uid\(\)\)/);
  assert.match(rlsFix, /private\.is_current_active_adult_guardian\(\)/);
  assert.match(rlsFix, /private\.has_staff_role/);
  assert.match(rlsFix, /guardian_preferences_select_participants/);
  assert.match(rlsFix, /safety_pings_select_authorized_parties/);
  assert.match(rlsFix, /link\.status = 'active'/);
  assert.match(rlsFix, /teen_consent_at/);
  assert.match(rlsFix, /guardian_consent_at/);
  assert.doesNotMatch(rlsFix, /using\s*\(\s*true\s*\)/i);
  assert.doesNotMatch(
    rlsFix,
    /from public\.profiles as guardian_profile/i,
    'participant policies must not query profiles inline through their own RLS dependency cycle',
  );
  assert.match(
    rlsFix,
    /revoke all on function private\.is_current_active_adult_guardian\(\)\s+from public, anon/i,
  );
  assert.match(
    rlsFix,
    /grant execute on function private\.is_current_active_adult_guardian\(\)\s+to authenticated, service_role/i,
  );
});
