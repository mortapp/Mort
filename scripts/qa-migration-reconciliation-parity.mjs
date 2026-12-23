import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, readdir } from "node:fs/promises";

const migrationsDirectory = new URL("../supabase/migrations/", import.meta.url);

const mappings = [
  {
    hostedTimestamp: "20260818233800",
    canonicalFile: "20260818200000_quick_accept_job_v1.sql",
    semanticHash: "4ae72e06347fb9118e1576b3099a0e544359a7256739e574f741da41286da713",
    aliasFile: "20260818233800_compatibility_alias_quick_accept_job_v1.sql",
  },
  {
    hostedTimestamp: "20260819003851",
    canonicalFile: "20260818210000_quick_accept_job_opt_in.sql",
    semanticHash: "8bc4f080788408736e6ea532f9e263020be1d0515bbc2a6f26d12d7b99036fcf",
    aliasFile: "20260819003851_compatibility_alias_quick_accept_job_opt_in.sql",
  },
  {
    hostedTimestamp: "20260819004344",
    canonicalFile: "20260819000000_job_site_precise_location_and_distance.sql",
    semanticHash: "293a14370f27b2b892d82d8bddfc829265ab7ee6433b399b65db7fad59daefdd",
    aliasFile: "20260819004344_compatibility_alias_job_site_precise_location_and_distance.sql",
  },
  {
    hostedTimestamp: "20260819004628",
    canonicalFile: "20260819000100_fix_job_private_location_address_nullable.sql",
    semanticHash: "0c10a23b6cb2f35e3c52142e9e31e7489b0d38a9dd83fdc60d70a999614af9ab",
    aliasFile: "20260819004628_compatibility_alias_fix_job_private_location_address_nullable.sql",
  },
  {
    hostedTimestamp: "20260819025837",
    canonicalFile: "20260819010000_leaderboard_v1.sql",
    semanticHash: "b4c843a01d79f3ed2e4513ec23d0580674505c632dc85a8fa90038bfc9dedac4",
    aliasFile: "20260819025837_compatibility_alias_leaderboard_v1.sql",
  },
  {
    hostedTimestamp: "20260820113638",
    canonicalFile: "20260820000000_apple_identity_controls.sql",
    semanticHash: "d5e6943fb89f76596d75016e2e5c8d217c0b727871d52fb0b6fe0486202680d6",
    aliasFile: "20260820113638_compatibility_alias_apple_identity_controls.sql",
  },
  {
    hostedTimestamp: "20260820122024",
    canonicalFile: "20260820120000_mort_spark_rewarded_ads.sql",
    semanticHash: "b99c7b0c6eb615a2234711c801a2ed5c749a0aabc0a4d71c37312046caa900c0",
    aliasFile: "20260820122024_compatibility_alias_mort_spark_rewarded_ads.sql",
  },
];

function executableSql(value) {
  return value
    .replace(/\r\n/g, "\n")
    .split("\n")
    .map((line) => line.replace(/^\s*--.*$/, ""))
    .join("\n")
    .replace(/\s+/g, " ")
    .trim();
}

function semanticHash(value) {
  return createHash("sha256").update(executableSql(value)).digest("hex");
}

for (const mapping of mappings) {
  const canonicalSql = await readFile(
    new URL(mapping.canonicalFile, migrationsDirectory),
    "utf8",
  );
  assert.equal(
    semanticHash(canonicalSql),
    mapping.semanticHash,
    `${mapping.canonicalFile} no longer matches the verified hosted SQL`,
  );

  const aliasSql = await readFile(
    new URL(mapping.aliasFile, migrationsDirectory),
    "utf8",
  ).catch(() => null);
  assert.ok(aliasSql, `missing compatibility alias ${mapping.aliasFile}`);
  assert.equal(
    executableSql(aliasSql),
    "",
    `${mapping.aliasFile} must remain an executable SQL no-op`,
  );
  assert.match(aliasSql, new RegExp(`HOSTED_TIMESTAMP=${mapping.hostedTimestamp}`));
  assert.match(aliasSql, new RegExp(`CANONICAL_LOCAL_MIGRATION=${mapping.canonicalFile}`));
  assert.match(aliasSql, new RegExp(`SEMANTIC_SHA256=${mapping.semanticHash}`));
  assert.match(aliasSql, /COMPARISON_RESULT=SEMANTICALLY_EQUIVALENT/);
}

const restoredHostedMigrations = [
  {
    file: "20260918032930_guardian_teen_summary_v1.sql",
    gitBlobSha: "65455e7593dbcb51612f71303ba808063b43f6a6",
  },
  {
    file: "20260918033424_guardian_teen_summary_privacy_hardening.sql",
    gitBlobSha: "b7581e982ea4953a64db139ff17cf2ab0c3070f1",
  },
  {
    file: "20260918033617_guardian_teen_summary_null_visibility_fix.sql",
    gitBlobSha: "c4754fccc9162bdbb2f8e57dc99bd0e5ed2b9a9a",
  },
];

function gitBlobSha(value) {
  const bytes = Buffer.byteLength(value, "utf8");
  return createHash("sha1").update(`blob ${bytes}\0`).update(value).digest("hex");
}

for (const migration of restoredHostedMigrations) {
  const sql = await readFile(new URL(migration.file, migrationsDirectory), "utf8");
  assert.equal(
    gitBlobSha(sql),
    migration.gitBlobSha,
    `${migration.file} no longer matches the hosted migration statement restored from migration history`,
  );
}


// Verify the 21 production migration sources recovered from the authoritative
// live ledger. This is a local integrity check against the read-only ledger
// reconciliation artifact; it does not replace the isolated database replay.
const ledgerReconciliation = JSON.parse(
  await readFile(
    new URL(
      "../supabase/production-baseline-migrations/LEDGER_SOURCE_RECONCILIATION_2026-12-07.json",
      import.meta.url,
    ),
    "utf8",
  ),
);
assert.equal(ledgerReconciliation.verified_count, 48);
assert.equal(ledgerReconciliation.migrations.length, 21);
assert.equal(ledgerReconciliation.recovered_ledger_migrations.length, 27);
const appliedProductionMigrations = await readFile(
  new URL(
    "../supabase/production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt",
    import.meta.url,
  ),
  "utf8",
);
for (const migration of ledgerReconciliation.migrations) {
  assert.ok(
    appliedProductionMigrations.split(/\r?\n/).includes(migration.file),
    `${migration.file} is absent from the applied production manifest`,
  );
  const bytes = await readFile(
    new URL(
      `../supabase/production-baseline-migrations/${migration.file}`,
      import.meta.url,
    ),
  );
  assert.equal(
    createHash("sha256").update(bytes).digest("hex"),
    migration.file_sha256,
    `${migration.file} no longer matches the reconciled source hash`,
  );
  const source = bytes.toString("utf8").replace(/\r\n/g, "\n");
  const sourceMd5 = (value) => createHash("md5").update(value).digest("hex");
  const exact = sourceMd5(source) === migration.ledger_statements_md5;
  const withoutFinalLf = source.endsWith("\n") &&
    sourceMd5(source.slice(0, -1)) === migration.ledger_statements_md5;
  assert.ok(
    exact || withoutFinalLf,
    `${migration.file} no longer matches its authoritative ledger payload`,
  );
  assert.equal(
    source.length - (exact ? 0 : 1),
    migration.ledger_statements_length,
    `${migration.file} ledger payload length changed`,
  );
}
// Verify the 27 exact statement payloads recovered from the Nov 13–15 ledger.
for (const migration of ledgerReconciliation.recovered_ledger_migrations) {
  const bytes = await readFile(
    new URL(
      `../supabase/production-baseline-recovery/ledger-2026-11-13-to-2026-11-15/${migration.file}`,
      import.meta.url,
    ),
  );
  assert.equal(
    createHash("sha256").update(bytes).digest("hex"),
    migration.file_sha256,
    `${migration.file} no longer matches its recovered source hash`,
  );
  const source = bytes.toString("utf8").replace(/\r\n/g, "\n");
  assert.ok(
    source.startsWith(migration.provenance_header),
    `${migration.file} provenance header changed`,
  );
  const payload = source.slice(migration.provenance_header.length);
  const candidates = new Set([
    payload,
    payload.startsWith("\n") ? payload.slice(1) : `\n${payload}`,
  ]);
  for (const candidate of [...candidates]) {
    candidates.add(candidate.endsWith("\n") ? candidate.slice(0, -1) : `${candidate}\n`);
  }
  assert.ok(
    [...candidates].some((candidate) =>
      candidate.length === migration.ledger_statements_length &&
      createHash("md5").update(candidate).digest("hex") ===
        migration.ledger_statements_md5
    ),
    `${migration.file} no longer matches its authoritative ledger payload`,
  );
}

const aliasFiles = (await readdir(migrationsDirectory))
  .filter((file) => file.includes("_compatibility_alias_"))
  .sort();
assert.deepEqual(
  aliasFiles,
  mappings.map((mapping) => mapping.aliasFile).sort(),
  "the compatibility alias set must contain exactly the seven verified mappings",
);

console.log(
  "[qa-migration-reconciliation-parity] Seven compatibility aliases remain verified no-ops, three restored hosted guardian migrations match their captured Git blob hashes, and 48 production migration sources match the authoritative ledger.",
);
