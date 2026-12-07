import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261205133200_stripe_guardian_owned_connect_v1.sql", import.meta.url),
  "utf8",
);

test("guardian Connect migration ends cleanly after webhook RPC grants", () => {
  const finalGrant = "grant execute on function public.stripe_server_finish_webhook_observation_v3(text,text,uuid,jsonb)\n  to service_role;";
  const finalGrantIndex = migration.lastIndexOf(finalGrant);
  assert.notEqual(finalGrantIndex, -1);
  assert.equal(migration.slice(finalGrantIndex + finalGrant.length).trim(), "");
  assert.equal((migration.match(/create or replace function public\.stripe_server_record_resolution_result\(/g) ?? []).length, 1);
});

test("guardian Connect migration has no orphaned resolution-result fragment", () => {
  const finalGrantIndex = migration.lastIndexOf("grant execute on function public.stripe_server_finish_webhook_observation_v3");
  const tail = migration.slice(finalGrantIndex);
  assert.doesNotMatch(tail, /\) then\s+raise exception 'provider_transfer_reference_required'/i);
  assert.doesNotMatch(tail, /v_resolution\.refund_amount_cents/);
});

test("resolution-result function keeps service-role and provider-reference guards", () => {
  const start = migration.indexOf("create or replace function public.stripe_server_record_resolution_result(");
  const end = migration.indexOf("\n$$;", start);
  assert.ok(start >= 0 && end > start);
  const body = migration.slice(start, end);
  assert.match(body, /perform private\.require_stripe_service_role\(\)/);
  assert.match(body, /provider_transfer_reference_required/);
  assert.match(body, /provider_refund_reference_required/);
});
