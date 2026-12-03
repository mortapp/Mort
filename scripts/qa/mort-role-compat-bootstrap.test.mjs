import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const bootstrap = readFileSync(
  new URL("../../supabase/migrations/20260730105959_mort_role_compat_enum_bootstrap.sql", import.meta.url),
  "utf8",
);
const laterHelper = readFileSync(
  new URL("../../supabase/migrations/20261114169900_private_schema_auth_helpers.sql", import.meta.url),
  "utf8",
);
const schoolEmail = readFileSync(
  new URL("../../supabase/migrations/20261031230849_require_verified_school_email_for_minors.sql", import.meta.url),
  "utf8",
);
const safety = readFileSync(
  new URL("../../supabase/migrations/20261031225301_fix_onboarding_safety_user_id_ambiguity.sql", import.meta.url),
  "utf8",
);
const teamHustle = readFileSync(
  new URL("../../supabase/migrations/20261115001000_harden_team_hustle_gate_and_capacity.sql", import.meta.url),
  "utf8",
);
const guardianAccess = readFileSync(
  new URL("../../supabase/migrations/20261101004500_require_active_guardian_for_teen_access.sql", import.meta.url),
  "utf8",
);
const guardianApproval = readFileSync(
  new URL("../../supabase/migrations/20261101013000_require_active_guardian_for_job_approval.sql", import.meta.url),
  "utf8",
);
const teamReview = readFileSync(
  new URL("../../supabase/migrations/20261115004000_add_team_hustle_staff_review.sql", import.meta.url),
  "utf8",
);
const earlyStaffHelper = readFileSync(
  new URL("../../supabase/migrations/20261031235900_bootstrap_active_staff_role_helper.sql", import.meta.url),
  "utf8",
);

test("production role enum is bootstrapped before identity migrations without altering profiles.role", () => {
  assert.match(bootstrap, /to_regtype\('public\.mort_role'\) is null/i);
  for (const role of ["pending", "teen", "adult", "admin", "moderator", "guardian"]) {
    assert.ok(bootstrap.includes(`'${role}'`));
  }
  assert.doesNotMatch(bootstrap, /alter table public\.profiles/i);
  assert.ok(
    "supabase/migrations/20260730105959_mort_role_compat_enum_bootstrap.sql" <
      "supabase/migrations/20260730110000_identity_provider_neutral_completion.sql",
  );
});

test("later production compatibility migration reuses an existing enum", () => {
  assert.match(laterHelper, /if to_regtype\('public\.mort_role'\) is null then/i);
});

test("school-email onboarding derives the enum from profiles.role instead of assuming mort_role", () => {
  assert.match(schoolEmail, /chosen_role text/i);
  assert.match(schoolEmail, /profile\.role::text is distinct from chosen_role/i);
  assert.match(
    schoolEmail,
    /jsonb_populate_record\(null::public\.profiles, jsonb_build_object\('role', chosen_role\)\)/i,
  );
  assert.doesNotMatch(schoolEmail, /public\.mort_role/);
});

test("onboarding safety and team-hustle mutations bridge the legacy profile enum explicitly", () => {
  assert.match(safety, /profile\.role::text = 'teen'/i);
  assert.doesNotMatch(safety, /public\.mort_role/);
  assert.match(teamHustle, /p\.role::text::public\.mort_role/);
});


test("guardian migrations compare profile enums through text and keep typed staff helper calls", () => {
  assert.match(guardianAccess, /guardian_profile\.role::text = 'guardian'/i);
  assert.match(guardianAccess, /guardian_profile\.role::text <> 'guardian'/i);
  assert.match(guardianApproval, /guardian_profile\.role::text = 'guardian'/i);
  assert.match(guardianApproval, /v_profile\.role::text <> 'teen'/i);
  assert.match(guardianApproval, /p\.role::text = 'teen'/i);
  assert.match(guardianApproval, /private\.current_role\(\) <> 'adult'::public\.mort_role/i);
  assert.match(teamReview, /p\.role::text::public\.mort_role, p\.date_of_birth into v_role, v_dob/i);
});


test("active staff helper exists before the first November policy and is idempotent later", () => {
  assert.match(earlyStaffHelper, /create table if not exists private\.user_roles/i);
  assert.match(earlyStaffHelper, /create or replace function private\.has_staff_role\(required_roles public\.mort_role\[\]\)/i);
  assert.match(earlyStaffHelper, /create or replace function private\.is_active_user\(\)/i);
  assert.match(earlyStaffHelper, /create or replace function private\.current_role\(\)/i);
  assert.match(earlyStaffHelper, /select p\.role::text::public\.mort_role[\s\S]*?where p\.id = \(select auth\.uid\(\)\)/i);
  assert.match(earlyStaffHelper, /revoke all on function private\.current_role\(\) from public, anon, authenticated, service_role/i);
  assert.match(earlyStaffHelper, /revoke all on schema private from public, anon, authenticated, service_role/i);
  assert.match(earlyStaffHelper, /revoke all on table private\.user_roles from public, anon, authenticated, service_role/i);
  assert.match(earlyStaffHelper, /revoke all on function private\.is_active_user\(\) from public, anon, authenticated, service_role/i);
  assert.match(earlyStaffHelper, /revoke all on function private\.has_staff_role\(public\.mort_role\[\]\) from public, anon, authenticated, service_role/i);
  assert.match(earlyStaffHelper, /grant usage on schema private to authenticated, service_role/i);
  assert.match(earlyStaffHelper, /grant execute on function private\.is_active_user\(\) to authenticated/i);
  assert.match(earlyStaffHelper, /grant execute on function private\.has_staff_role\(public\.mort_role\[\]\) to authenticated/i);
  assert.match(earlyStaffHelper, /revoke all on function private\.has_staff_role\(public\.mort_role\[\]\) from public, anon/i);
  assert.match(earlyStaffHelper, /p\.account_status = 'active'[\s\S]*?p\.role::text in \('teen', 'adult', 'admin', 'moderator'\)/i);
  assert.match(earlyStaffHelper, /security definer\s+set search_path = ''/i);
  assert.match(earlyStaffHelper, /where ur\.user_id = \(select auth\.uid\(\)\)/i);
  assert.doesNotMatch(earlyStaffHelper, /insert into private\.user_roles/i);
  assert.match(laterHelper, /create table if not exists private\.user_roles/i);
  assert.match(laterHelper, /create or replace function private\.has_staff_role/i);
  assert.match(laterHelper, /create or replace function private\.is_active_user/i);
  assert.match(laterHelper, /create or replace function private\.current_role\(\)/i);
  assert.match(laterHelper, /create or replace function private\.mort_age_years\(p_date_of_birth date\)/i);
});

test("production marketplace, verification, and application enums bootstrap with exact labels", () => {
  const expected = [
    ["mort_job_status", ["draft", "open", "paused", "filled", "in_progress", "completed", "cancelled", "under_review"]],
    ["mort_verification_status", ["not_started", "pending", "verified", "rejected", "expired", "needs_review"]],
    ["mort_application_status", ["submitted", "withdrawn", "shortlisted", "accepted", "rejected", "cancelled"]],
  ];
  for (const [type, labels] of expected) {
    assert.ok(bootstrap.includes(`to_regtype('public.${type}') is null`), "missing idempotent guard for " + type);
    const pattern = new RegExp("create type public\\." + type + " as enum \\(([\\s\\S]*?)\\);", "i");
    const match = bootstrap.match(pattern);
    assert.ok(match, "missing enum declaration for " + type);
    const actualLabels = [...match[1].matchAll(/'([^']+)'/g)].map((entry) => entry[1]);
    assert.deepEqual(actualLabels, labels, "unexpected labels/order for " + type);
  }
});
