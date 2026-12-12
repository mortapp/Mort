import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (p) => readFileSync(new URL(`../../${p}`, import.meta.url), "utf8");
const reader = read("supabase/production-baseline-migrations/20261212151014_password_attestation_secret_service_reader.sql");
const invite = read("supabase/production-baseline-migrations/20261212150755_accept_guardian_invite_structured_response.sql");
const guard = read("supabase/functions/password-guard/index.ts");
const applied = read("supabase/production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt");

test("attestation secret reader is service_role only", () => {
  assert.match(reader, /public\.service_get_password_attestation_secret\(\)/);
  assert.match(reader, /security definer/i);
  assert.match(reader, /set search_path\s*=\s*''/i);
  assert.match(reader, /revoke all on function public\.service_get_password_attestation_secret\(\) from public, anon, authenticated/i);
  assert.match(reader, /grant execute on function public\.service_get_password_attestation_secret\(\) to service_role/i);
  assert.doesNotMatch(reader, /grant execute[^;]*to [^;]*(anon|authenticated)/i);
});

test("password-guard prefers env secret, falls back to Vault reader, and fails closed", () => {
  assert.match(guard, /Deno\.env\.get\("MORT_PASSWORD_ATTESTATION_SECRET"\)/);
  assert.match(guard, /service_get_password_attestation_secret/);
  assert.match(guard, /data\.length >= 32/);
  assert.doesNotMatch(guard, /console\.(log|info|debug)\([^)]*attestationSecret/);
});

test("accept_guardian_invite returns structured link_id and keeps grants tight", () => {
  assert.match(invite, /returns jsonb/i);
  assert.match(invite, /jsonb_build_object\('ok', true, 'link_id', link\.id\)/);
  assert.match(invite, /revoke all on function public\.accept_guardian_invite\(text\) from public, anon/i);
  assert.doesNotMatch(invite, /grant execute[^;]*accept_guardian_invite[^;]*anon/i);
});

test("applied manifest records the new production migrations", () => {
  for (const f of [
    "20261212150316_support_human_operations_port.sql",
    "20261212150755_accept_guardian_invite_structured_response.sql",
    "20261212151014_password_attestation_secret_service_reader.sql",
  ]) assert.ok(applied.includes(f), f);
});
