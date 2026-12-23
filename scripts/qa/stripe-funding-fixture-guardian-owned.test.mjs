import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const helper = readFileSync(
  new URL("../stripe-policy-qa-helpers.mjs", import.meta.url),
  "utf8",
);
const fixture = helper.slice(helper.indexOf("export async function createFundingFixture"));

test("funding quote fixtures bind a guardian-owned recipient mapping", () => {
  assert.match(fixture, /'guardian'/);
  assert.match(fixture, /insert into public\.guardian_connections/);
  assert.match(fixture, /insert into private\.stripe_guardian_payment_authorizations/);
  assert.match(fixture, /insert into private\.stripe_guardian_recipient_mappings/);
  assert.match(fixture, /ids\.connectedAccount, ids\.guardian/);
  assert.doesNotMatch(fixture, /ids\.connectedAccount, ids\.teen/);
});
