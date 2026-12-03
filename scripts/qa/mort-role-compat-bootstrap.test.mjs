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

test("production role enum is bootstrapped before identity migrations without altering profiles.role", () => {
  assert.match(bootstrap, /to_regtype\('public\.mort_role'\) is null/i);
  for (const role of ["pending", "teen", "adult", "admin", "moderator", "guardian"]) {
    assert.match(bootstrap, new RegExp(`'\u005c\${role}'`));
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
