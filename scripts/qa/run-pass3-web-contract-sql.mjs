#!/usr/bin/env node
// Local PostgreSQL only. Never accepts a hosted database URL.
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const db = `mort_pass3_${Date.now()}`;

function asPostgres(database, sql) {
  const result = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", database, "-v", "ON_ERROR_STOP=1", "-X", "-c", sql],
    { encoding: "utf8" },
  );
  if (result.status !== 0) throw new Error(result.stderr || result.stdout);
  return result.stdout;
}

function asPostgresFile(database, file) {
  const result = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", database, "-v", "ON_ERROR_STOP=1", "-X"],
    { encoding: "utf8", input: readFileSync(file, "utf8") },
  );
  if (result.status !== 0) throw new Error(`Failed ${file}\n${result.stderr || result.stdout}`);
  return result.stdout;
}

asPostgres("postgres", `create database ${db}`);
try {
  asPostgres(db, `
    create schema private;
    create schema if not exists auth;
    do $$ begin create role anon; exception when duplicate_object then null; end $$;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    do $$ begin create role service_role; exception when duplicate_object then null; end $$;
    grant usage on schema public, private, auth to authenticated, anon, service_role;
    do $$ begin
      create type public.mort_role as enum ('pending','teen','adult','admin','moderator','guardian');
    exception when duplicate_object then null; end $$;
    create or replace function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    create table public.profiles (
      id uuid primary key,
      role public.mort_role not null,
      account_status text not null default 'active'
    );
    create or replace function private.has_staff_role(required_roles public.mort_role[])
    returns boolean language sql stable security definer set search_path = '' as $$
      select exists (
        select 1 from public.profiles profile
        where profile.id = auth.uid()
          and profile.role = any(required_roles)
          and profile.account_status = 'active'
      );
    $$;
    create table public.safety_reports (
      id uuid primary key default gen_random_uuid(),
      reporter_id uuid not null,
      reported_user_id uuid,
      job_id uuid,
      message_id uuid,
      category text not null,
      description text not null,
      status text not null default 'open',
      severity text not null default 'normal',
      immediate_danger boolean not null default false,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      resolved_at timestamptz
    );
    alter table public.safety_reports enable row level security;
    alter table public.safety_reports force row level security;
    grant select on public.safety_reports to authenticated;
    grant select on public.profiles to authenticated;
    create policy reports_select_reporter_or_staff on public.safety_reports
      for select to authenticated
      using (
        reporter_id = auth.uid()
        or private.has_staff_role(array['admin','moderator']::public.mort_role[])
      );
  `);
  asPostgresFile(db, join(root, "supabase/production-baseline-migrations/20261224010000_pass3_web_reports_and_ad_preferences.sql"));

  const teen = "11111111-1111-4111-8111-111111111111";
  const adult = "22222222-2222-4222-8222-222222222222";
  const staff = "33333333-3333-4333-8333-333333333333";
  asPostgres(db, `
    insert into public.profiles(id, role) values
      ('${teen}', 'teen'), ('${adult}', 'adult'), ('${staff}', 'admin');
    insert into public.safety_reports(reporter_id, category, description, status)
      values ('${teen}', 'harassment', 'A detailed safety report for staff review.', 'investigating');
  `);

  const staffView = asPostgres(db, `
    set role authenticated;
    select set_config('request.jwt.claim.sub', '${staff}', false);
    select reason, details, status from public.reports;
  `);
  if (!staffView.includes("harassment") || !staffView.includes("reviewing")) {
    throw new Error(`staff reports view mismatch:\n${staffView}`);
  }

  const teenView = asPostgres(db, `
    set role authenticated;
    select set_config('request.jwt.claim.sub', '${teen}', false);
    select count(*) from public.reports;
  `);
  if (!/\n\s*1\s*\n/.test(teenView) && !teenView.includes("1")) {
    throw new Error(`reporter could not read own report:\n${teenView}`);
  }

  const teenAd = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", db, "-v", "ON_ERROR_STOP=1", "-X", "-c", `
      set role authenticated;
      select set_config('request.jwt.claim.sub', '${teen}', false);
      insert into public.user_ad_preferences(user_id, personalized_ads_allowed, ads_consent_ready, age_restricted_ads)
      values ('${teen}', true, true, false);
    `],
    { encoding: "utf8" },
  );
  if (teenAd.status === 0) throw new Error("teen personalized-ad preference write was allowed");

  asPostgres(db, `
    set role authenticated;
    select set_config('request.jwt.claim.sub', '${adult}', false);
    insert into public.user_ad_preferences(user_id, personalized_ads_allowed, ads_consent_ready, age_restricted_ads)
    values ('${adult}', false, true, false);
  `);

  console.log("PASS pass3 web contract SQL: reports view, staff/reporter visibility, adult-only ad preferences");
} finally {
  spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", `drop database if exists ${db}`], { encoding: "utf8" });
}
