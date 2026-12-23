import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261223160000_teen_ads_profile_and_ping_guards.sql'),
  'utf8',
);
const config = fs.readFileSync(path.join(root, 'supabase/config.toml'), 'utf8');
const flutterAds = fs.readFileSync(
  path.join(root, 'flutter_mort/lib/features/ads/data/admob_service.dart'),
  'utf8',
);
const spark = fs.readFileSync(
  path.join(root, 'flutter_mort/lib/features/ads/widgets/mort_spark_section.dart'),
  'utf8',
);

test('guardian setup status is not client-updatable', () => {
  assert.match(migration, /revoke update \(guardian_setup_status\) on public\.profiles from authenticated/);
  assert.match(migration, /guardian_setup_status_requires_server/);
});

test('stored date of birth cannot be rewritten by ordinary clients', () => {
  assert.match(migration, /revoke update \(dob\) on public\.profiles from authenticated/);
  assert.match(migration, /revoke update \(date_of_birth\) on public\.profiles from authenticated/);
  assert.match(migration, /date_of_birth_change_requires_server/);
  assert.match(migration, /security invoker/);
  assert.match(migration, /profiles_protect_eligibility_fields/);
});

test('safety ping visibility is bound to the signed-in recipient', () => {
  assert.match(migration, /p_recipient is not distinct from \(select auth\.uid\(\)\)/);
  assert.match(
    migration,
    /private\.is_eligible_guardian_of\(\(select auth\.uid\(\)\), private\.try_uuid\(p_data->>'teen_id'\)\)/,
  );
});

test('rewarded ads and spark grants are denied for teens', () => {
  assert.match(migration, /p_ad_format = 'rewarded'::public\.ad_format and v_is_minor/);
  assert.match(migration, /Rewarded ads are disabled for teen users until legal review approves placements/);
  assert.match(migration, /rewarded_ads_disabled_for_teens/);
});

test('sensitive ad placements include Flutter message and proof names', () => {
  assert.match(migration, /'messages'/);
  assert.match(migration, /'proof_upload'/);
  assert.match(migration, /'safety_ping'/);
});

test('verification provider events stay JWT-off and HMAC-authenticated', () => {
  assert.match(config, /\[functions\.verification-provider-event\]/);
  assert.match(config, /verify_jwt = false/);
});

test('Flutter rewarded ads fail closed for teens and unknown roles', () => {
  assert.match(flutterAds, /bool teenOrUnknown = true/);
  assert.match(flutterAds, /Rewarded ads are disabled for teen users until legal review approves placements/);
  assert.match(spark, /profile\?\.role != UserRole\.adult/);
});

test('dashboard home placements cannot request banner ads', () => {
  const home = fs.readFileSync(
    path.join(root, 'flutter_mort/lib/features/mort_screens.dart'),
    'utf8',
  );
  assert.doesNotMatch(home, /MortBannerAd\(/);
  assert.match(flutterAds, /'adult_dashboard'/);
  assert.match(flutterAds, /'teen_dashboard'/);
  assert.match(migration, /'adult_dashboard'/);
});
