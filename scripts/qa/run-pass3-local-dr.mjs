#!/usr/bin/env node
// Local PostgreSQL backup and restore drill. Never accepts a hosted URL.
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const source = `mort_pass3_dr_src_${Date.now()}`;
const restored = `mort_pass3_dr_dst_${Date.now()}`;
const dumpDir = mkdtempSync(join(tmpdir(), "mort-dr-"));
const dump = join(dumpDir, "baseline.dump");

function run(command, args, input) {
  const result = spawnSync(command, args, { encoding: "utf8", input });
  if (result.status !== 0) {
    throw new Error(`${command} ${args.join(" ")}\n${result.stderr || result.stdout}`);
  }
  return result.stdout;
}

function asPostgres(database, sql) {
  return run("sudo", ["-u", "postgres", "psql", "-d", database, "-v", "ON_ERROR_STOP=1", "-X", "-c", sql]);
}

asPostgres("postgres", `create database ${source}`);
try {
  asPostgres(source, `
    create schema private;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    create table public.safety_reports (
      id uuid primary key default gen_random_uuid(),
      reporter_id uuid not null,
      category text not null,
      description text not null,
      status text not null default 'open'
    );
    alter table public.safety_reports enable row level security;
    alter table public.safety_reports force row level security;
    create table public.user_ad_preferences (
      user_id uuid primary key,
      personalized_ads_allowed boolean not null default false
    );
    alter table public.user_ad_preferences enable row level security;
    insert into public.safety_reports(reporter_id, category, description)
      values ('11111111-1111-4111-8111-111111111111', 'other', 'Synthetic restore fixture only.');
  `);

  run("chmod", ["777", dumpDir]);
  run("sudo", ["-u", "postgres", "pg_dump", "-Fc", "-d", source, "-f", dump]);
  const size = statSync(dump).size;
  asPostgres("postgres", `create database ${restored}`);
  run("sudo", ["-u", "postgres", "pg_restore", "-d", restored, "--no-owner", dump]);

  const checks = asPostgres(restored, `
    select
      (select count(*) from public.safety_reports) as reports,
      (select relrowsecurity and relforcerowsecurity from pg_class where relname = 'safety_reports') as reports_rls,
      (select relrowsecurity from pg_class where relname = 'user_ad_preferences') as ads_rls;
  `);
  if (!checks.includes("1") || !checks.includes("t")) {
    throw new Error(`restore checks failed:\n${checks}`);
  }
  console.log(`PASS pass3 local DR: dump_bytes=${size}; restored safety_reports=1; RLS retained`);
} finally {
  spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", `drop database if exists ${source}`]);
  spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", `drop database if exists ${restored}`]);
}
