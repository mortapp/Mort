import assert from "node:assert/strict";
import test from "node:test";

import { createHostedRestoreClientConfig } from "./dr-lib.mjs";

const TEST_TARGET = "abcdefghijklmnopqrst";

test("hosted restore routes through the Supabase pooler for the exact confirmed project", () => {
  const config = createHostedRestoreClientConfig({
    targetRef: TEST_TARGET,
    password: "synthetic-test-password",
  });

  assert.equal(config.host, "aws-0-us-east-2.pooler.supabase.com");
  assert.equal(config.port, 5432);
  assert.equal(config.database, "postgres");
  assert.equal(config.user, `postgres.${TEST_TARGET}`);
  assert.equal(config.password, "synthetic-test-password");
  assert.equal(config.ssl.rejectUnauthorized, true);
  assert.match(config.ssl.ca, /BEGIN CERTIFICATE/);
});

test("hosted restore refuses the live production and deleted project references", () => {
  for (const targetRef of ["jxbnrkasktbhtiujkhay", "rakjydmgwwgtdislanbt"]) {
    assert.throws(
      () => createHostedRestoreClientConfig({ targetRef, password: "test" }),
      /dr_target_forbidden/,
    );
  }
});

test("hosted restore rejects malformed project references and missing passwords", () => {
  for (const targetRef of ["", "short", "ABCDEFGHIJKLMNOPQRST", "abcdefghijklmnopqrst-extra"]) {
    assert.throws(
      () => createHostedRestoreClientConfig({ targetRef, password: "test" }),
      /dr_target_ref_invalid/,
    );
  }
  assert.throws(
    () => createHostedRestoreClientConfig({ targetRef: TEST_TARGET, password: "" }),
    /supabase_db_password_required/,
  );
});
