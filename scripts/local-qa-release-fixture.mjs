#!/usr/bin/env node
// LOCAL ONLY. After `supabase db reset` the dev migration chain leaves
// public.mort_release_control in its fail-closed default (unconfigured +
// maintenance). Production runs production_public with the marketplace
// enabled, so local regression mirrors those values here. Verification
// intake stays closed, matching production. Refuses to touch any database
// that is not on the loopback interface.
import pg from "pg";

const url = process.env.SUPABASE_DB_URL ?? "";
if (process.env.MORT_QA_LOCAL_SUPABASE !== "true") {
  throw new Error("Refusing: MORT_QA_LOCAL_SUPABASE=true is required.");
}
const host = (() => { try { return new URL(url).hostname; } catch { return ""; } })();
if (!["127.0.0.1", "localhost", "::1", "[::1]"].includes(host)) {
  throw new Error(`Refusing: SUPABASE_DB_URL host '${host || "(unset)"}' is not loopback.`);
}

const client = new pg.Client({ connectionString: url });
await client.connect();
try {
  await client.query("begin");
  await client.query("select set_config('mort.internal_update', 'true', true)");
  const { rows } = await client.query(`
    update public.mort_release_control
    set release_mode = 'production_public',
        maintenance_mode = false,
        public_marketplace_enabled = true,
        real_document_collection = true,
        verification_intake_approved = false,
        updated_at = now()
    where is_primary
    returning release_mode, maintenance_mode, public_marketplace_enabled, verification_intake_approved
  `);
  if (rows.length !== 1) throw new Error("Local mort_release_control primary row is missing.");
  await client.query("commit");
  console.log(`[local-qa-release-fixture] PASS: ${JSON.stringify(rows[0])}`);
} catch (error) {
  await client.query("rollback").catch(() => {});
  throw error;
} finally {
  await client.end();
}
