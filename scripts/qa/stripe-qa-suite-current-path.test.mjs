import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const suites = readFileSync(new URL("../stripe-qa-suites.mjs", import.meta.url), "utf8");

test("payment amount forgery QA inspects the quote-bound funding path", () => {
  const start = suites.indexOf("async function checkPaymentAmountForgery");
  const end = suites.indexOf("async function checkPaymentIdempotency");
  const check = suites.slice(start, end);
  assert.match(check, /stripe_server_create_job_funding_quote_v1/);
  assert.match(check, /legacy_percentage_funding_path_disabled_use_quote_v1/);
  assert.match(check, /consumed\.authoritative_total_cents/);
  assert.match(check, /quoteSource\.includes\("public\.job_payment_obligations"\)/);
  assert.doesNotMatch(check, /source\.includes\("public\.job_payment_obligations"\)/);
});

test("Stripe QA follows current webhook, funding, and guardian transfer contracts", () => {
  assert.match(suites, /stripe_server_claim_webhook_event_v3/);
  assert.match(suites, /stripe_server_finish_webhook_observation_v3/);
  assert.match(suites, /waiting for verified provider confirmation/);
  assert.match(suites, /eligible_guardian_connected_account_required/);
  assert.match(suites, /observation\.ts/);
});

test("funding fixtures no longer seed a teen-owned connected account", () => {
  const helper = readFileSync(
    new URL("../stripe-policy-qa-helpers.mjs", import.meta.url),
    "utf8",
  );
  assert.match(helper, /stripe_guardian_recipient_mappings/);
  assert.match(helper, /ids\.connectedAccount, ids\.guardian/);
});

