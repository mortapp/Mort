// Restore drill for a REAL production feature-data backup.
//
//   MORT_RESTORE_SNAPSHOT=/path/remote-feature-data-<ref>-<ts>.json \
//   MORT_RESTORE_DRILL_DB_URL=postgresql://postgres:postgres@127.0.0.1:55322/postgres \
//   node scripts/dr/restore-production-feature-backup.mjs
//
// The target must be a disposable LOCAL database built from the production
// replica chain (scripts/qa/replica/build-and-test.sh with BUILD_ONLY=1).
// Refuses any non-local host. Never prints row contents or identifiers; the
// report contains only table names, counts, hashes and constraint names.

import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";

import pg from "pg";

import { quoteIdentifier } from "../backup-feature-snapshot.mjs";

const fail = (message) => {
  console.error(`[prod-restore-drill] FAIL: ${message}`);
  process.exit(1);
};

const snapshotPath = process.env.MORT_RESTORE_SNAPSHOT;
const dbUrl = process.env.MORT_RESTORE_DRILL_DB_URL ?? "postgresql://postgres:postgres@127.0.0.1:55322/postgres";
const reportPath = process.env.MORT_RESTORE_REPORT ?? "prod-restore-report.json";
const expectedSha = (process.env.MORT_RESTORE_EXPECTED_SHA256 ?? "").toUpperCase();
if (!snapshotPath) fail("set MORT_RESTORE_SNAPSHOT");
const host = new URL(dbUrl).hostname;
if (!["127.0.0.1", "localhost"].includes(host)) fail(`refusing non-local database host ${host}`);

const body = readFileSync(snapshotPath);
const sha256 = createHash("sha256").update(body).digest("hex").toUpperCase();
if (expectedSha && expectedSha !== sha256) fail(`snapshot SHA-256 ${sha256} does not match expected ${expectedSha}`);
const snapshot = JSON.parse(body.toString("utf8"));
if (snapshot.projectRef !== "jxbnrkasktbhtiujkhay") fail("snapshot is not a production feature-data snapshot");
const keys = Object.keys(snapshot.tables ?? {});
if (!keys.length) fail("snapshot contains no tables");

const qualify = (key) => key.split(".").map(quoteIdentifier).join(".");
const client = new pg.Client({ connectionString: dbUrl });
await client.connect();

const started = Date.now();
const report = {
  generatedAt: new Date().toISOString(),
  snapshotGeneratedAt: snapshot.generatedAt,
  snapshotSha256: sha256,
  tables: keys.length,
  rowsInSnapshot: 0,
  rowsRestored: 0,
  fingerprintMismatches: [],
  missingTables: [],
  columnDrift: [],
  orphanedForeignKeys: [],
  authReferencesNotInScope: [],
};
try {
  const { rows: present } = await client.query(`
    select format('%s.%s', table_schema, table_name) as key from information_schema.tables
    where table_type = 'BASE TABLE' and table_schema in ('public','storage')`);
  const presentSet = new Set(present.map((r) => r.key));
  report.missingTables = keys.filter((k) => !presentSet.has(k));
  if (report.missingTables.length) fail(`target is missing snapshot tables: ${report.missingTables.join(", ")}`);

  await client.query("begin");
  await client.query("set local session_replication_role = replica");
  for (const key of keys) {
    const [schema, table] = key.split(".");
    const rows = snapshot.tables[key];
    report.rowsInSnapshot += rows.length;
    await client.query(`delete from ${qualify(key)}`);
    if (!rows.length) continue;
    const { rows: cols } = await client.query(`
      select column_name, identity_generation from information_schema.columns
      where table_schema = $1 and table_name = $2 and is_generated = 'NEVER'
      order by ordinal_position`, [schema, table]);
    const list = cols.map((c) => quoteIdentifier(c.column_name)).join(", ");
    const overriding = cols.some((c) => c.identity_generation === "ALWAYS") ? "overriding system value" : "";
    await client.query(
      `insert into ${qualify(key)} (${list}) ${overriding}
       select ${list} from jsonb_populate_recordset(null::${qualify(key)}, $1::jsonb)`,
      [JSON.stringify(rows)],
    );
  }
  await client.query("commit");
  report.restoreMs = Date.now() - started;

  // Fingerprint: canonical jsonb text of every row, order-independent, for the
  // snapshot (as captured) and for the restored target table.
  for (const key of keys) {
    const { rows: src } = await client.query(`
      select count(*)::int as n, md5(coalesce(string_agg(v, E'\\n' order by v), '')) as h
      from (select to_jsonb(jsonb_populate_record(null::${qualify(key)}, e))::text as v
            from jsonb_array_elements($1::jsonb) e) s`,
      [JSON.stringify(snapshot.tables[key])]);
    // Normalizing through the table's row type makes the comparison value-
    // based (the backup writer serializes numerics as JS numbers, so 25.00 is
    // stored as 25). Column drift is checked separately so a missing or extra
    // column can never be hidden by that normalization.
    const { rows: drift } = await client.query(`
      with snap as (select distinct jsonb_object_keys(e) k from jsonb_array_elements($1::jsonb) e),
           tgt as (select column_name::text k from information_schema.columns where table_schema = $2 and table_name = $3)
      select (select coalesce(array_agg(k order by k), '{}') from snap where k not in (select k from tgt)) as snapshot_only,
             (select coalesce(array_agg(k order by k), '{}') from tgt where k not in (select k from snap)) as target_only`,
      [JSON.stringify(snapshot.tables[key]), ...key.split(".")]);
    if (snapshot.tables[key].length && (drift[0].snapshot_only.length || drift[0].target_only.length)) {
      report.columnDrift.push({ table: key, snapshotOnly: drift[0].snapshot_only, targetOnly: drift[0].target_only });
    }
    const { rows: dst } = await client.query(`
      select count(*)::int as n, md5(coalesce(string_agg(v, E'\\n' order by v), '')) as h
      from (select to_jsonb(t)::text as v from ${qualify(key)} t) s`);
    report.rowsRestored += dst[0].n;
    if (src[0].n !== dst[0].n || src[0].h !== dst[0].h) {
      // Column-level diagnosis (names only): key-set drift and per-column hashes.
      const { rows: diag } = await client.query(`
        with s as (select e from jsonb_array_elements($1::jsonb) e),
             d as (select to_jsonb(t) e from ${qualify(key)} t),
             cols as (select distinct k from (select jsonb_object_keys(e) k from s union all select jsonb_object_keys(e) from d) x)
        select k,
               (select count(*) from s where s.e ? k)::int as in_snapshot,
               (select count(*) from d where d.e ? k)::int as in_restored,
               (select md5(coalesce(string_agg(coalesce(s.e->>k,'<null>'), ',' order by coalesce(s.e->>k,'<null>')),'')) from s)
                 = (select md5(coalesce(string_agg(coalesce(d.e->>k,'<null>'), ',' order by coalesce(d.e->>k,'<null>')),'')) from d) as same
        from cols order by k`, [JSON.stringify(snapshot.tables[key])]);
      const differing = diag.filter((r) => !r.same || r.in_snapshot !== r.in_restored)
        .map((r) => ({ column: r.k, inSnapshot: r.in_snapshot, inRestored: r.in_restored, valuesMatch: r.same }));
      report.fingerprintMismatches.push({ table: key, snapshotRows: src[0].n, restoredRows: dst[0].n, hashMatch: src[0].h === dst[0].h, differingColumns: differing });
    }
  }

  const { rows: fks } = await client.query(`
    select co.conname,
           format('%I.%I', n.nspname, c.relname) as child,
           format('%I.%I', rn.nspname, r.relname) as parent,
           rn.nspname as parent_schema,
           (select array_agg(format('%I', a.attname) order by k.ord)
              from unnest(co.conkey) with ordinality k(attnum, ord)
              join pg_attribute a on a.attrelid = co.conrelid and a.attnum = k.attnum) as child_cols,
           (select array_agg(format('%I', a.attname) order by k.ord)
              from unnest(co.confkey) with ordinality k(attnum, ord)
              join pg_attribute a on a.attrelid = co.confrelid and a.attnum = k.attnum) as parent_cols
    from pg_constraint co
    join pg_class c on c.oid = co.conrelid join pg_namespace n on n.oid = c.relnamespace
    join pg_class r on r.oid = co.confrelid join pg_namespace rn on rn.oid = r.relnamespace
    where co.contype = 'f' and n.nspname in ('public','storage')`);
  for (const fk of fks) {
    const notNull = fk.child_cols.map((col) => `ch.${col} is not null`).join(" and ");
    const join = fk.child_cols.map((col, i) => `p.${fk.parent_cols[i]} = ch.${col}`).join(" and ");
    const { rows } = await client.query(
      `select count(*)::int as n from ${fk.child} ch where ${notNull}
         and not exists (select 1 from ${fk.parent} p where ${join})`);
    if (rows[0].n > 0) {
      const entry = { constraint: fk.conname, child: fk.child, parent: fk.parent, orphanRows: rows[0].n };
      // auth.* is outside the feature-data backup scope; these references are
      // expected to dangle in a public-only restore and need the auth export.
      if (fk.parent_schema === "auth") report.authReferencesNotInScope.push(entry);
      else report.orphanedForeignKeys.push(entry);
    }
  }
} finally {
  await client.end();
}

writeFileSync(reportPath, JSON.stringify(report, null, 2) + "\n");
console.log(`[prod-restore-drill] snapshot sha256=${sha256} tables=${report.tables} rows=${report.rowsInSnapshot}`);
console.log(`[prod-restore-drill] restored rows=${report.rowsRestored} in ${report.restoreMs}ms`);
console.log(`[prod-restore-drill] fingerprint mismatches=${report.fingerprintMismatches.length}`);
for (const m of report.fingerprintMismatches) console.log(`  - ${m.table}: snapshot=${m.snapshotRows} restored=${m.restoredRows} hash_match=${m.hashMatch}`);
for (const m of report.fingerprintMismatches) for (const c of m.differingColumns ?? []) console.log(`    ${m.table}.${c.column}: in_snapshot=${c.inSnapshot} in_restored=${c.inRestored} values_match=${c.valuesMatch}`);
console.log(`[prod-restore-drill] column drift tables=${report.columnDrift.length}`);
for (const d of report.columnDrift) console.log(`  - ${d.table}: snapshot_only=${d.snapshotOnly.join("|")} target_only=${d.targetOnly.join("|")}`);
console.log(`[prod-restore-drill] orphaned public/storage foreign keys=${report.orphanedForeignKeys.length}`);
for (const o of report.orphanedForeignKeys) console.log(`  - ${o.child} -> ${o.parent} (${o.constraint}): ${o.orphanRows}`);
console.log(`[prod-restore-drill] references to auth.* (outside backup scope)=${report.authReferencesNotInScope.length}`);
for (const o of report.authReferencesNotInScope) console.log(`  - ${o.child} -> ${o.parent} (${o.constraint}): ${o.orphanRows}`);
if (report.fingerprintMismatches.length) fail("restored data does not match the production snapshot");
if (report.columnDrift.length) fail("snapshot and target schemas differ");
if (report.orphanedForeignKeys.length) fail("restored data has orphaned public/storage foreign keys");
console.log("[prod-restore-drill] PASS");
