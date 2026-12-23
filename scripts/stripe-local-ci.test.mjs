import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { allocatePorts, close, isolatedConfig, listen, localEnvironment, portCount, safeCliDiagnostics } from "./stripe-local-ci.mjs";

const id = "mort-stripe-ci-abcdef123456";
const ports = Array.from({ length: portCount }, (_, i) => 41234 + i);
const db = "postgresql://postgres:postgres@127.0.0.1:41235/postgres";
const api = "http://127.0.0.1:41234";
const config = readFileSync(new URL("../supabase/config.toml", import.meta.url), "utf8");

test("isolated config replaces all host ports and preserves application settings", () => {
  const changed = isolatedConfig(id, ports)(config);
  assert.match(changed, /^project_id = "mort-stripe-ci-abcdef123456"/);
  assert.match(changed, /\[db\][^\[]*port = 41235\nshadow_port = 41236/);
  assert.match(changed, /\[db.pooler\]\nport = 41237/);
  assert.match(changed, /\[inbucket\]\nport = 41239\nsmtp_port = 41240\npop3_port = 41241/);
  assert.match(changed, /\[edge_runtime\][^\[]*policy = "per_worker"[^\[]*inspector_port = 41243/);
  assert.match(changed, /\[functions\.identity-verification-webhook\]\nverify_jwt = false/);
  assert.doesNotMatch(changed, /\b5432[123]\b|project_id = "mort-mobile"/);
  assert.equal(new Set([...changed.matchAll(/(?:^|_)port = (\d+)/gm)].map((match) => match[1])).size, portCount);
});

test("validates the project namespace and ports and refuses a duplicate section", () => {
  assert.throws(() => isolatedConfig("mort-mobile", ports), /Invalid/);
  assert.throws(() => isolatedConfig(id, Array(portCount).fill(54322)), /Invalid/);
  assert.throws(() => isolatedConfig(id, ports)(`${config}\n[db]\nport=54322`), /Duplicate/);
});

test("allocates distinct host ports without touching an occupied port", async () => {
  const blocker = await listen();
  const occupied = blocker.address().port;
  try {
    await assert.rejects(listen(occupied), { code: "EADDRINUSE" });
    const selected = await allocatePorts();
    assert.equal(new Set(selected).size, portCount);
    assert.ok(!selected.includes(occupied));
    await assert.rejects(listen(occupied), { code: "EADDRINUSE" });
  } finally {
    await close(blocker);
  }
});

test("status accepts only exact local endpoints and both local keys", () => {
  const status = `API_URL="${api}"\nDB_URL="${db}"\nANON_KEY="local-anon"\nSERVICE_ROLE_KEY="local-service"\n`;
  assert.equal(localEnvironment(status, ports).MORT_QA_LOCAL_SUPABASE, "true");
  assert.equal(localEnvironment(status, ports).SUPPORT_SCHEMA_READY, "true");
  const source = readFileSync(new URL("./stripe-local-ci.mjs", import.meta.url), "utf8");
  assert.match(source, /writeFileSync\(join\(dest, "functions", "\.env"\), "SUPPORT_SCHEMA_READY=true\\n"\)/);
  assert.throws(() => localEnvironment(status.replace(api, "https://example.test"), ports), /expected local endpoints/);
  assert.throws(() => localEnvironment(status.replace(db, db.replace("41235", "54322")), ports), /expected local endpoints/);
  assert.throws(() => localEnvironment(status.replace("local-service", ""), ports), /endpoints and keys/);
});


test("startup diagnostics retain actionable failures while redacting secrets and PII", () => {
  const safe = safeCliDiagnostics([
    "container api exited with code 1",
    "ERROR: postgres://postgres:secret-password@db.internal:5432/postgres",
    "failed secret=sk_test_123456 and key=eyJabc123.def456.ghi789",
    "user michael@example.com denied access",
  ].join("\n"));
  assert.match(safe, /container api exited/);
  assert.match(safe, /ERROR:/);
  assert.match(safe, /failed/);
  assert.match(safe, /denied/);
  assert.doesNotMatch(safe, /secret-password|sk_test_123456|michael@example\.com|eyJabc123/);
  assert.match(safe, /\[redacted/);
});


test("local Stripe regression CI installs Deno before the Edge Function suite", () => {
  const workflow = readFileSync(new URL("../.github/workflows/mort-ci.yml", import.meta.url), "utf8");
  const job = workflow.split("  stripe-local-regression:")[1]?.split("\n  backup-restore-drill:")[0] ?? "";
  assert.match(job, /denoland\/setup-deno@v2/);
  assert.match(job, /deno-version: v2\.x/);
  assert.match(job, /stripe-local-ci\.mjs/);
});

test("startup diagnostics retain the failure at the end of long CLI output", () => {
  const output = `noise ${"x".repeat(25000)}\nERROR: migration failed at final step`
  const safe = safeCliDiagnostics(output)
  assert.ok(safe.endsWith("ERROR: migration failed at final step"))
  assert.ok(safe.length <= 20000)
})
