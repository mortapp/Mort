import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261101001500_hide_jobs_from_inactive_posters.sql", import.meta.url),
  "utf8",
);
const feedCompatibilityMigration = readFileSync(
  new URL("../../supabase/migrations/20261216190000_split_marketplace_feed_json_payload.sql", import.meta.url),
  "utf8",
);
const eligibilityCompatibilityMigration = readFileSync(
  new URL("../../supabase/migrations/20261216200000_restore_application_eligibility_error_codes.sql", import.meta.url),
  "utf8",
);
const messagingSafetyQa = readFileSync(
  new URL("../qa-messaging-safety-state-machine.mjs", import.meta.url),
  "utf8",
);
const mutualTrustQa = readFileSync(
  new URL("../mutual-trust-qa-suites.mjs", import.meta.url),
  "utf8",
);
const pinConcurrencyQa = readFileSync(
  new URL("../qa-job-pin-concurrency.mjs", import.meta.url),
  "utf8",
);
const guardianOptionalQa = readFileSync(
  new URL("../qa-guardian-optional.mjs", import.meta.url),
  "utf8",
);
const safetyRateLimitQa = readFileSync(
  new URL("../qa-safety-action-rate-limits.mjs", import.meta.url),
  "utf8",
);
const conversationMemberCompatibilityMigration = readFileSync(
  new URL("../../supabase/migrations/20261216201917_conversation_member_schema_compatibility.sql", import.meta.url),
  "utf8",
);
const guardianAgeAsOfMigration = readFileSync(
  new URL("../../supabase/migrations/20261216205407_guardian_age_transition_as_of.sql", import.meta.url),
  "utf8",
);
const guardianLinkRlsMigration = readFileSync(
  new URL("../../supabase/migrations/20261216210139_guardian_link_rls_status_visibility.sql", import.meta.url),
  "utf8",
);

test("marketplace visibility compares jobs and verification enums through text", () => {
  assert.match(migration, /j\.status::text = 'open'/i);
  assert.match(migration, /vc\.status::text = 'verified'/i);
  assert.match(migration, /v_job\.status::text <> 'open'/i);
  assert.match(migration, /v_profile\.role::text <> 'teen'/i);
  assert.doesNotMatch(migration, /public\.mort_job_status|public\.mort_verification_status|v_profile\.role\s*<>/i);
});

test("marketplace reads continue to enforce active posters, release state and verification", () => {
  assert.match(migration, /p\.account_status = 'active'/i);
  assert.match(migration, /v_release\.public_marketplace_enabled/i);
  assert.match(migration, /v_release\.maintenance_mode/i);
  assert.match(migration, /private\.has_staff_role/i);
});

test("feed payload is split below PostgreSQL's 100-argument function limit without changing keys", () => {
  const payloadKeys = (sql) => {
    const start = sql.indexOf("v_items := v_items || jsonb_build_array(jsonb_build_object(");
    assert.notEqual(start, -1, "feed JSON payload expression exists");
    const end = sql.indexOf("'quick_accept_eligible'", start);
    assert.notEqual(end, -1, "final feed payload field exists");
    return [...sql.slice(start, end).matchAll(/^\s*'([^']+)'\s*,/gm)].map((match) => match[1]);
  };
  const originalKeys = payloadKeys(migration);
  const updatedKeys = payloadKeys(feedCompatibilityMigration);
  assert.deepEqual(updatedKeys, originalKeys.filter((key) => !["zip_code", "special_instructions"].includes(key)));
  assert.ok(originalKeys.length > 50, "regression fixture exercises the PostgreSQL 100-argument boundary");
  assert.match(feedCompatibilityMigration, /\)\s*\|\| jsonb_build_object\(/i);
  assert.match(feedCompatibilityMigration, /'distance_calculated', false/i);
  assert.doesNotMatch(feedCompatibilityMigration, /'zip_code'\s*,|'special_instructions'\s*,|'client_request_id'\s*,|'safety_scan_reasons'\s*,/i);
  assert.match(feedCompatibilityMigration, /v_job\.acceptable_transportation_methods\s*&&\s*v_profile\.transportation_methods/i);
  assert.match(feedCompatibilityMigration, /A saved travel method matches\. Distance is not calculated/i);
  assert.match(feedCompatibilityMigration, /v_profile\.is_test_account\s+or\s+\(not coalesce\(j\.is_test, false\) and not coalesce\(j\.created_by_qa, false\)\)/i);
  assert.equal((feedCompatibilityMigration.match(/invalid_job_feed_cursor/g) || []).length, 2);
});

test("application eligibility keeps distinct assigned and closed-job response codes", () => {
  assert.match(eligibilityCompatibilityMigration, /v_job\.status::text in \('assigned', 'in_progress', 'proof_submitted'\)[\s\S]*?'job_already_assigned'/i);
  assert.match(eligibilityCompatibilityMigration, /v_job\.status::text <> 'open' or not v_job\.applications_open[\s\S]*?'job_not_open'/i);
  assert.match(eligibilityCompatibilityMigration, /v_job\.safety_review_status <> 'approved' or \(v_job\.expires_at is not null and v_job\.expires_at <= now\(\)\)[\s\S]*?'job_not_available'/i);
  assert.match(eligibilityCompatibilityMigration, /auth\.uid\(\)/i);
  assert.match(eligibilityCompatibilityMigration, /v_job\.requires_guardian_approval and not v_guardian_linked/i);
  assert.match(eligibilityCompatibilityMigration, /to_jsonb\(gl\)->>'teen_user_id'[\s\S]*?to_jsonb\(gl\)->>'teen_id'/i);
  assert.doesNotMatch(eligibilityCompatibilityMigration, /gl\.teen_user_id|gl\.teen_consent_at|gl\.guardian_consent_at/i);
});

test("local messaging QA seeds synthetic age cases only through the local-only fixture guard", () => {
  assert.match(messagingSafetyQa, /key: "teen", role: "teen", seedVerifiedAgeCase: true/);
  assert.match(messagingSafetyQa, /key: "outsider", role: "teen", seedVerifiedAgeCase: true/);
  assert.match(readFileSync(new URL("../feature-qa-helpers.mjs", import.meta.url), "utf8"), /if \(!localQa\)[\s\S]*Verified age-case fixtures are permitted only on the isolated local QA database/);
  assert.match(mutualTrustQa, /identityStatus !== "verified"[\s\S]*?definition\.withoutDob === true[\s\S]*?seedVerifiedAgeCase: true/);
  assert.match(pinConcurrencyQa, /key: "teen", role: "teen", seedVerifiedAgeCase: true/);
  assert.match(pinConcurrencyQa, /key: "outsider", role: "teen", seedVerifiedAgeCase: true/);
  assert.match(guardianOptionalQa, /key: "teen", role: "teen", seedVerifiedAgeCase: true/);
  assert.match(guardianOptionalQa, /key: "agedTeen", role: "teen", seedVerifiedAgeCase: true/);
  assert.match(guardianOptionalQa, /guardianRequiredEligibility\.data\?\.code === "guardian_approval_required"/);
});

test("generic conversation membership compatibility is conditional and client-inaccessible", () => {
  assert.match(conversationMemberCompatibilityMigration, /if to_regclass\('public\.conversation_members'\) is null then/i);
  assert.match(conversationMemberCompatibilityMigration, /create view public\.conversation_members\s+with \(security_invoker = true\)[\s\S]*?from public\.conversation_participants/i);
  assert.match(conversationMemberCompatibilityMigration, /revoke all on public\.conversation_members from public, anon, authenticated/i);
  assert.match(conversationMemberCompatibilityMigration, /add column conversation_id uuid\s+references public\.conversations\(id\)/i);
  assert.match(conversationMemberCompatibilityMigration, /security definer\s+set search_path = ''[\s\S]*?select conversation\.id into new\.conversation_id[\s\S]*?where conversation\.legacy_thread_id = new\.thread_id/i);
  assert.match(conversationMemberCompatibilityMigration, /before insert or update of thread_id, conversation_id[\s\S]*?execute function private\.sync_generic_message_conversation_id/i);
  assert.match(conversationMemberCompatibilityMigration, /revoke all on function private\.sync_generic_message_conversation_id\(\) from public, anon, authenticated/i);
  assert.match(conversationMemberCompatibilityMigration, /relation\.relname = 'job_applications'[\s\S]*?relation\.relkind = 'v'[\s\S]*?attname = 'applicant_id'/i);
  assert.match(conversationMemberCompatibilityMigration, /create or replace view public\.job_applications\s+with \(security_invoker = true\)[\s\S]*?application\.teen_id as applicant_id/i);
});

test("urgent report rate-limit QA asserts the RPC's actual response field", () => {
  assert.match(safetyRateLimitQa, /urgentAfterRoutineLimit\.data\?\.immediate_danger === true/);
  assert.doesNotMatch(safetyRateLimitQa, /immediate_danger_guidance/);
});

test("guardian age-transition QA uses a service-only as-of worker without DOB mutation", () => {
  assert.match(guardianAgeAsOfMigration, /private\.apply_guardian_age_transitions_at\([\s\S]*?p_as_of_date date[\s\S]*?set search_path = ''/i);
  assert.match(guardianAgeAsOfMigration, /private\.is_minor_teen_at\(connection\.teen_id, p_as_of_date\)/i);
  assert.match(guardianAgeAsOfMigration, /private\.apply_guardian_age_transitions_at\(current_date\)/i);
  assert.match(guardianAgeAsOfMigration, /revoke all on function private\.is_minor_teen_at\(uuid, date\),[\s\S]*?from public, anon, authenticated/i);
  assert.match(guardianAgeAsOfMigration, /grant execute on function private\.is_minor_teen_at\(uuid, date\),[\s\S]*?to service_role/i);
  assert.match(guardianOptionalQa, /set local role service_role[\s\S]*?apply_guardian_age_transitions_at\(\$1::date\)/i);
  assert.doesNotMatch(guardianOptionalQa, /update public\.profiles set role = 'adult', dob/i);
});

test("guardian link RLS hides revoked links while preserving teen and authorized staff reads", () => {
  assert.match(guardianLinkRlsMigration, /guardian_user_id = \(select auth\.uid\(\)\)[\s\S]*?status::text in \('invited', 'active'\)[\s\S]*?private\.is_current_active_adult_guardian\(\)/i);
  assert.match(guardianLinkRlsMigration, /teen_user_id = \(select auth\.uid\(\)\)/i);
  assert.match(guardianLinkRlsMigration, /private\.has_staff_role\(ARRAY\['admin'::public\.mort_role, 'moderator'::public\.mort_role\]\)/i);
  assert.match(guardianLinkRlsMigration, /guardian_id = \(select auth\.uid\(\)\)[\s\S]*?status::text in \('invited', 'active'\)/i);
});
