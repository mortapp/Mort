#!/usr/bin/env node
// Local PostgreSQL only. Never accepts a hosted database URL.
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const db = `mort_youth_elig_${Date.now()}`;
const migration = join(
  root,
  "supabase/migrations/20261230180000_teen_youth_work_eligibility.sql",
);

function asPostgres(database, sql) {
  const result = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", database, "-v", "ON_ERROR_STOP=1", "-X", "-c", sql],
    { encoding: "utf8" },
  );
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout || `postgres psql failed on ${database}`);
  }
  return result.stdout;
}

function asPostgresFile(database, sql) {
  const result = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", database, "-v", "ON_ERROR_STOP=1", "-X"],
    { encoding: "utf8", input: sql },
  );
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout);
  }
  return result.stdout;
}

function scalar(sql) {
  const result = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", db, "-v", "ON_ERROR_STOP=1", "-X", "-t", "-A", "-c", sql],
    { encoding: "utf8" },
  );
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout || `scalar query failed`);
  }
  return result.stdout.trim();
}

asPostgres("postgres", `create database ${db}`);
let failed = 0;
const results = [];

function check(name, actual, expected) {
  const ok = String(actual) === String(expected);
  results.push({ name, ok, actual, expected });
  if (!ok) failed += 1;
  console.log(`${ok ? "PASS" : "FAIL"} ${name} actual=${actual} expected=${expected}`);
}

try {
  asPostgres(db, `
    create schema if not exists auth;
    create schema if not exists private;
    do $$ begin create role anon; exception when duplicate_object then null; end $$;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    do $$ begin create role service_role; exception when duplicate_object then null; end $$;
    create extension if not exists pgcrypto;
    create or replace function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    create table public.profiles (
      id uuid primary key,
      role text not null,
      account_status text not null default 'active',
      date_of_birth date,
      dob date
    );
    create table public.jobs (
      id uuid primary key,
      category text not null,
      title text not null,
      summary text,
      description text,
      starts_at timestamptz,
      ends_at timestamptz,
      estimated_duration_minutes integer,
      estimated_minutes integer
    );
    create table public.applications (
      id uuid primary key default gen_random_uuid(),
      job_id uuid not null,
      teen_id uuid not null,
      status text not null
    );
    create table public.legal_documents (
      id uuid primary key default gen_random_uuid(),
      document_key text unique not null,
      title text not null,
      publication_status text not null
    );
    create table public.legal_document_versions (
      id uuid primary key default gen_random_uuid(),
      document_id uuid not null references public.legal_documents(id),
      version_label text not null,
      content_hash text,
      content_markdown text,
      effective_at timestamptz,
      publication_status text not null,
      created_at timestamptz not null default now()
    );
  `);

  const full = readFileSync(migration, "utf8");
  const engine = full.split("CREATE OR REPLACE FUNCTION public.list_open_jobs_page")[0];
  asPostgresFile(db, engine);

  const teen13 = "11111111-1111-1111-1111-111111111113";
  const teen14 = "11111111-1111-1111-1111-111111111114";
  const teen15 = "11111111-1111-1111-1111-111111111115";
  const teen16 = "11111111-1111-1111-1111-111111111116";
  const teen17 = "11111111-1111-1111-1111-111111111117";
  const adult18 = "11111111-1111-1111-1111-111111111118";
  const unknown = "11111111-1111-1111-1111-111111111100";
  const adultRoleMinor = "11111111-1111-1111-1111-111111111119";

  asPostgres(db, `
    insert into public.profiles(id, role, date_of_birth) values
      ('${teen13}', 'teen', (current_date - interval '13 years 2 months')::date),
      ('${teen14}', 'teen', (current_date - interval '14 years 1 month')::date),
      ('${teen15}', 'teen', (current_date - interval '15 years 1 month')::date),
      ('${teen16}', 'teen', (current_date - interval '16 years 1 month')::date),
      ('${teen17}', 'teen', (current_date - interval '17 years 1 month')::date),
      ('${adult18}', 'adult', (current_date - interval '18 years 1 month')::date),
      ('${unknown}', 'teen', null),
      ('${adultRoleMinor}', 'adult', (current_date - interval '15 years 1 month')::date);
  `);

  const jobs = {
    clean: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1",
    tutor: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2",
    deliver: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3",
    unknownCat: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4",
    mower: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5",
    schoolHours: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6",
    late: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa7",
    longDay: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa8",
    okEvening: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa9",
    curfew: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa10",
    noSchedule: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa11",
  };

  // Use a fixed Wednesday in Indianapolis that is a school day under default rules:
  // 2026-12-16 is a Wednesday outside the June 1-Labor Day window.
  asPostgres(db, `
    insert into public.jobs(id, category, title, summary, description, starts_at, ends_at) values
      ('${jobs.clean}', 'cleaning', 'Kitchen tidy', 'Household cleaning', 'Wipe counters and sweep the kitchen floor.',
        '2026-12-16 16:00:00-05', '2026-12-16 18:00:00-05'),
      ('${jobs.tutor}', 'tutoring', 'Algebra help', 'Tutoring session', 'Help with algebra homework after school.',
        '2026-12-16 16:00:00-05', '2026-12-16 18:00:00-05'),
      ('${jobs.deliver}', 'delivery where legally appropriate', 'Package drop', 'Delivery', 'Deliver a package by car.',
        '2026-12-16 16:00:00-05', '2026-12-16 17:00:00-05'),
      ('${jobs.unknownCat}', 'underwater welding', 'Unknown task', 'Unknown', 'Unlisted category work.',
        '2026-12-16 16:00:00-05', '2026-12-16 17:00:00-05'),
      ('${jobs.mower}', 'lawn care', 'Mow lawn', 'Yard', 'Use a power mower on the front lawn.',
        '2026-12-19 10:00:00-05', '2026-12-19 12:00:00-05'),
      ('${jobs.schoolHours}', 'cleaning', 'Midday clean', 'Household', 'Clean during the school day.',
        '2026-12-16 10:00:00-05', '2026-12-16 12:00:00-05'),
      ('${jobs.late}', 'tutoring', 'Late tutoring', 'Tutoring', 'Evening tutoring session.',
        '2026-12-16 18:00:00-05', '2026-12-16 20:30:00-05'),
      ('${jobs.longDay}', 'cleaning', 'Long clean', 'Household', 'Long household cleaning block.',
        '2026-12-16 15:30:00-05', '2026-12-16 19:00:00-05'),
      ('${jobs.okEvening}', 'tutoring', 'After school tutor', 'Tutoring', 'Help with algebra after school.',
        '2026-12-16 16:00:00-05', '2026-12-16 18:00:00-05'),
      ('${jobs.curfew}', 'tutoring', 'Night tutor', 'Tutoring', 'Late tutoring session.',
        '2026-12-16 21:00:00-05', '2026-12-16 23:30:00-05'),
      ('${jobs.noSchedule}', 'cleaning', 'Flexible clean', 'Household', 'Clean sometime this week.',
        null, null);
  `);

  const evalSql = (teen, job) =>
    `select private.evaluate_teen_job_eligibility('${teen}'::uuid, '${job}'::uuid, '2026-12-16 12:00:00-05'::timestamptz)->>'code'`;

  check("age13_cleaning_allowed", scalar(evalSql(teen13, jobs.clean)), "eligible");
  check("age13_tutoring_denied", scalar(evalSql(teen13, jobs.tutor)), "category_not_allowed_for_age");
  check("age14_tutoring_allowed", scalar(evalSql(teen14, jobs.okEvening)), "eligible");
  check("age15_tutoring_allowed", scalar(evalSql(teen15, jobs.okEvening)), "eligible");
  check("age16_tutoring_allowed", scalar(evalSql(teen16, jobs.okEvening)), "eligible");
  check("age17_tutoring_allowed", scalar(evalSql(teen17, jobs.okEvening)), "eligible");
  check("age18_delivery_not_youth_blocked", scalar(evalSql(adult18, jobs.deliver)), "eligible");
  check("unknown_age_denied", scalar(evalSql(unknown, jobs.clean)), "unknown_age");
  check("unknown_category_denied", scalar(evalSql(teen16, jobs.unknownCat)), "unknown_job_category");
  check("delivery_denied_all_teens", scalar(evalSql(teen17, jobs.deliver)), "category_not_allowed_for_age");
  check("age14_mower_hazard_denied", scalar(evalSql(teen14, jobs.mower)), "hazardous_work_blocked");
  check("age14_school_hours_denied", scalar(evalSql(teen14, jobs.schoolHours)), "school_hours_blocked");
  check("age14_late_end_denied", scalar(evalSql(teen14, jobs.late)), "outside_allowed_hours");
  check("age14_daily_hours_denied", scalar(evalSql(teen14, jobs.longDay)), "daily_hours_exceeded");
  check("age16_curfew_denied", scalar(evalSql(teen16, jobs.curfew)), "curfew_blocked");
  check("missing_schedule_denied", scalar(evalSql(teen14, jobs.noSchedule)), "schedule_required");
  check(
    "adult_role_under18_cannot_bypass",
    scalar(evalSql(adultRoleMinor, jobs.tutor)),
    "eligible",
  );
  check(
    "adult_role_under18_delivery_denied",
    scalar(evalSql(adultRoleMinor, jobs.deliver)),
    "category_not_allowed_for_age",
  );

  // Boundary ages: day before 14th birthday remains 13; 18th birthday is adult.
  asPostgres(db, `
    update public.profiles set date_of_birth = '2012-12-17' where id = '${teen13}';
    update public.profiles set date_of_birth = '2008-12-16' where id = '${adult18}';
  `);
  check("boundary_still_13", scalar(evalSql(teen13, jobs.tutor)), "category_not_allowed_for_age");
  check("boundary_turns_18", scalar(evalSql(adult18, jobs.deliver)), "eligible");

  // Public-safety curfew switch: under-15 blocked at 21:30 when enabled.
  asPostgres(db, `
    update public.jurisdiction_safety_policies
      set public_safety_curfew_enabled = true
      where rule_set_version = 'indy-youth-work-2026-12-30-draft-1';
    insert into public.jobs(id, category, title, summary, description, starts_at, ends_at) values
      ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa12', 'tutoring', 'Evening tutor', 'Tutoring', 'Help with algebra after dinner.',
        '2026-12-16 20:00:00-05', '2026-12-16 21:30:00-05');
  `);
  check(
    "public_safety_curfew_age16",
    scalar(evalSql(teen16, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa12")),
    "curfew_blocked",
  );

  // Bypass attempt: direct application insert for a denied job must fail.
  let bypassBlocked = false;
  try {
    asPostgres(db, `
      insert into public.applications(job_id, teen_id, status)
      values ('${jobs.deliver}', '${teen17}', 'submitted');
    `);
  } catch (error) {
    bypassBlocked = String(error.message).includes("not available")
      || String(error.message).includes("category")
      || String(error.message).includes("job");
  }
  check("direct_insert_bypass_blocked", bypassBlocked, true);

  // Allowed insert still works.
  asPostgres(db, `
    insert into public.applications(job_id, teen_id, status)
    values ('${jobs.clean}', '${teen13}', 'submitted');
  `);
  check(
    "allowed_insert_succeeds",
    scalar(`select count(*) from public.applications where teen_id = '${teen13}'`),
    "1",
  );

  // Rule set remains unapproved.
  check(
    "rule_set_unapproved",
    scalar(`select review_status from public.youth_work_rule_sets where version_label = 'indy-youth-work-2026-12-30-draft-1'`),
    "draft_attorney_review",
  );

  // Published legal document RPC returns stored published text only.
  asPostgres(db, `
    insert into public.legal_documents(id, document_key, title, publication_status)
    values ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb1', 'privacy_policy', 'Privacy', 'published');
    insert into public.legal_document_versions(document_id, version_label, content_markdown, effective_at, publication_status)
    values ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb1', 'PUB-1', repeat('Published privacy text. ', 20), now() - interval '1 day', 'published');
  `);
  check(
    "published_privacy_text_returned",
    scalar(`select public.get_published_legal_document('privacy')->>'ok'`),
    "true",
  );
  check(
    "draft_terms_not_invented",
    scalar(`select public.get_published_legal_document('terms')->>'code'`),
    "published_legal_document_unavailable",
  );

  if (failed) {
    console.error(`FAILED ${failed} checks`);
    process.exit(1);
  }
  console.log(`PASS ${results.length} checks, 0 failed, 0 skipped`);
} finally {
  spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", `drop database if exists ${db}`], {
    encoding: "utf8",
  });
}
