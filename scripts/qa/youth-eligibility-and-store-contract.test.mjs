import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const read = (rel) => readFileSync(join(root, rel), "utf8");

test("youth eligibility migrations stay unapproved and dual-chain", () => {
  const generic = read("supabase/migrations/20261230180000_teen_youth_work_eligibility.sql");
  const production = read("supabase/production-baseline-migrations/20261230180000_teen_youth_work_eligibility.sql");
  for (const sql of [generic, production]) {
    assert.match(sql, /draft_attorney_review/);
    assert.match(sql, /indy-youth-work-2026-12-30-draft-1/);
    assert.match(sql, /must not bypass youth work rules/);
    assert.match(sql, /public_safety_curfew_enabled/);
    assert.doesNotMatch(sql, /approved_by_counsel_reference\s*=/);
    assert.match(sql, /review_status text not null default 'draft_attorney_review'/);
    assert.doesNotMatch(sql, /set review_status = 'approved'/);
  }
  assert.match(read("supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt"), /20261230180000_teen_youth_work_eligibility\.sql/);
});

test("legal screens load published documents from the catalog RPC", () => {
  const screen = read("flutter_mort/lib/features/mort_screens.dart");
  const repo = read("flutter_mort/lib/data/repositories/legal_contract_repository.dart");
  assert.match(repo, /get_published_legal_document/);
  assert.match(screen, /publishedLegalDocument/);
  assert.match(screen, /content_markdown/);
});

test("store disclosure artifacts match the bundled ads SDK", () => {
  const workbook = read("docs/play-final/MORT_DATA_SAFETY_FINAL_WORKBOOK.md");
  const pubspec = read("flutter_mort/pubspec.yaml");
  assert.match(pubspec, /google_mobile_ads:/);
  assert.match(workbook, /google_mobile_ads/);
  assert.doesNotMatch(workbook, /AdMob and RevenueCat SDKs are not bundled/);
  assert.equal(read("app-ads.txt").trim(), "google.com, pub-9883419411387958, DIRECT, f08c47fec0942fa0");
  assert.equal(read("flutter_mort/web/app-ads.txt").trim(), "google.com, pub-9883419411387958, DIRECT, f08c47fec0942fa0");
  assert.match(read("flutter_mort/ios/Runner/PrivacyInfo.xcprivacy"), /NSPrivacyTracking/);
  assert.match(read("flutter_mort/ios/Runner.xcodeproj/project.pbxproj"), /PrivacyInfo.xcprivacy/);
});

test("rewarded ads stay denied for under-18 accounts even in the Adult role", () => {
  const button = read("flutter_mort/lib/features/ads/widgets/mort_rewarded_ad_button.dart");
  assert.match(button, /age < 18/);
  assert.match(button, /DateOfBirthParser\.ageOn/);
});
