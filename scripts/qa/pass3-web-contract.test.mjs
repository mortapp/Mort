import assert from "node:assert/strict";
import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import test from "node:test";

const mort = new URL("../..", import.meta.url).pathname;
const webCandidates = [
  process.env.MORT_WEB_ROOT,
  "/agent/repos/mort-web",
  join(mort, "../mort-web"),
].filter(Boolean);
const web = webCandidates.find((candidate) => existsSync(join(candidate, "app")) && existsSync(join(candidate, "lib")));
const read = (root, relative) => readFileSync(join(root, relative), "utf8");
const fixture = JSON.parse(read(mort, "scripts/qa/mort-web-pr51-contract.json"));

function walk(dir, acc = []) {
  for (const name of readdirSync(dir)) {
    if (["node_modules", ".next", ".git"].includes(name)) continue;
    const full = join(dir, name);
    if (statSync(full).isDirectory()) walk(full, acc);
    else acc.push(full);
  }
  return acc;
}

function productionSql() {
  const files = [
    join(mort, "supabase/production-baseline-recovery/production-baseline-2026-11-12.sql"),
    ...walk(join(mort, "supabase/production-baseline-migrations")).filter((file) => file.endsWith(".sql")),
  ];
  return files.map((file) => readFileSync(file, "utf8")).join("\n");
}

test("iOS unsigned CI uses macos-15 and selects Xcode 26.3", () => {
  const workflow = read(mort, ".github/workflows/mort-ci.yml");
  const job = workflow.split("  ios-unsigned-build:")[1]?.split("\n  guardian-optionality-contract:")[0] ?? "";
  assert.match(job, /runs-on: macos-15/);
  assert.match(job, /xcode-select -s \/Applications\/Xcode_26\.3\.app/);
  assert.doesNotMatch(job, /runs-on: macos-26/);
});

test("mort-web production contracts exist for reports, ads, disputes, and support", () => {
  const sql = productionSql();
  const pending = read(mort, "supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt");
  const pass3 = read(mort, "supabase/production-baseline-migrations/20261224010000_pass3_web_reports_and_ad_preferences.sql");
  assert.match(sql, /create or replace view public\.reports/i);
  assert.match(pass3, /security_invoker = true/);
  assert.match(pass3, /report\.category as reason/);
  assert.match(pass3, /report\.description as details/);
  assert.match(pass3, /create table if not exists public\.user_ad_preferences/);
  assert.match(pass3, /profile\.role = 'adult'/);
  assert.match(pass3, /force row level security/);
  assert.doesNotMatch(pass3, /disable row level security/i);
  assert.match(sql, /create or replace function public\.review_payment_dispute\(/);
  assert.match(sql, /create or replace function public\.admin_update_report_status\(/);
  assert.match(pending, /20261224010000_pass3_web_reports_and_ad_preferences\.sql/);
});

function scanWebContract(webRoot) {
  const files = walk(join(webRoot, "app")).concat(walk(join(webRoot, "lib"))).filter((file) => /\.(ts|tsx|mjs)$/.test(file));
  const tables = new Set();
  const rpcs = new Set();
  for (const file of files) {
    const text = readFileSync(file, "utf8");
    for (const match of text.matchAll(/\.from\(\s*['"]([a-z0-9_]+)['"]/g)) tables.add(match[1]);
    for (const match of text.matchAll(/\.rpc\(\s*['"]([a-z0-9_]+)['"]/g)) rpcs.add(match[1]);
  }
  return { tables: [...tables].sort(), rpcs: [...rpcs].sort() };
}

test("mort-web PR #51 contract inventory is covered by production SQL", () => {
  const sql = productionSql();
  const missingTables = fixture.tables.filter((name) => {
    const table = new RegExp(`create table(?: if not exists)? public\\.${name}\\b`, "i");
    const view = new RegExp(`create(?: or replace)? view public\\.${name}\\b`, "i");
    return !table.test(sql) && !view.test(sql);
  });
  const missingRpcs = fixture.rpcs.filter((name) => !new RegExp(`function public\\.${name}\\s*\\(`, "i").test(sql));
  assert.deepEqual(missingTables, []);
  assert.deepEqual(missingRpcs, []);
});

test("optional mort-web checkout still matches the pinned PR #51 inventory", () => {
  if (!web) return;
  const scanned = scanWebContract(web);
  assert.deepEqual(scanned.tables, fixture.tables);
  assert.deepEqual(scanned.rpcs, fixture.rpcs);
});
