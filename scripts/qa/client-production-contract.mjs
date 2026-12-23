#!/usr/bin/env node
// Compare Flutter RPC/table references with production schema source.
// Source-derived only. Does not query the live catalog.

import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');

function walk(dir, acc = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, acc);
    else acc.push(full);
  }
  return acc;
}

function collect(regex, files) {
  const names = new Set();
  for (const file of files) {
    const text = fs.readFileSync(file, 'utf8');
    for (const match of text.matchAll(regex)) names.add(match[1]);
  }
  return names;
}

function sqlObjects(sqlText) {
  const rpcs = new Set();
  const tables = new Set();
  for (const match of sqlText.matchAll(/create(?:\s+or\s+replace)?\s+function\s+(?:public\.)?([a-z0-9_]+)\s*\(/gi)) {
    rpcs.add(match[1].toLowerCase());
  }
  for (const match of sqlText.matchAll(/CREATE(?:\s+OR\s+REPLACE)?\s+FUNCTION\s+public\.([a-z0-9_]+)\s*\(/g)) {
    rpcs.add(match[1].toLowerCase());
  }
  for (const match of sqlText.matchAll(/create\s+table(?:\s+if\s+not\s+exists)?\s+(?:public\.)?([a-z0-9_]+)/gi)) {
    tables.add(match[1].toLowerCase());
  }
  for (const match of sqlText.matchAll(/CREATE TABLE(?:\s+IF NOT EXISTS)?\s+public\.([a-z0-9_]+)/g)) {
    tables.add(match[1].toLowerCase());
  }
  return { rpcs, tables };
}

const dartFiles = walk(path.join(root, 'flutter_mort/lib')).filter((file) => file.endsWith('.dart'));
const clientRpcs = collect(/\.rpc\(\s*'([a-z0-9_]+)'/g, dartFiles);
const clientTables = collect(/\.from\(\s*'([a-z0-9_]+)'/g, dartFiles);

const productionFiles = [
  path.join(root, 'supabase/production-baseline-recovery/production-baseline-2026-11-12.sql'),
  ...walk(path.join(root, 'supabase/production-baseline-migrations')).filter((file) => file.endsWith('.sql')),
];
const productionSql = productionFiles.map((file) => fs.readFileSync(file, 'utf8')).join('\n');
const production = sqlObjects(productionSql);

const missingRpcs = [...clientRpcs].filter((name) => !production.rpcs.has(name)).sort();
const missingTables = [...clientTables].filter((name) => !production.tables.has(name)).sort();

const report = {
  clientRpcCount: clientRpcs.size,
  clientTableCount: clientTables.size,
  missingRpcCount: missingRpcs.length,
  missingTableCount: missingTables.length,
  missingRpcs,
  missingTables,
};
console.log(JSON.stringify(report, null, 2));
if (process.argv.includes('--fail-on-missing') && (missingRpcs.length || missingTables.length)) {
  process.exit(1);
}
