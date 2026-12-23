#!/usr/bin/env node
// Local PostgreSQL only. Never accepts a hosted database URL.
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = new URL("../..", import.meta.url).pathname;
const db = `mort_stripe_baseline_${Date.now()}`;
const psql = (database, sql, extra = []) => {
  const result = spawnSync(
    "psql",
    ["-d", database, "-v", "ON_ERROR_STOP=1", "-X", "-q", ...extra, "-c", sql],
    { encoding: "utf8" },
  );
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout || `psql failed on ${database}`);
  }
  return result.stdout;
};
const psqlFile = (database, file) => {
  const result = spawnSync(
    "psql",
    ["-d", database, "-v", "ON_ERROR_STOP=1", "-X", "-f", file],
    { encoding: "utf8" },
  );
  if (result.status !== 0) {
    throw new Error(`Failed ${file}\n${result.stderr || result.stdout}`);
  }
  return result.stdout;
};

psql("postgres", `create database ${db}`);
try {
  psql(db, `
    create schema if not exists auth;
    create schema if not exists private;
    create schema if not exists extensions;
    create extension if not exists pgcrypto with schema extensions;
    do $$ begin create role anon; exception when duplicate_object then null; end $$;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    do $$ begin create role service_role; exception when duplicate_object then null; end $$;
    grant usage on schema private to service_role, authenticated, anon;
    grant usage on schema public to service_role, authenticated, anon;
    grant usage on schema extensions to service_role, authenticated, anon;
    create table auth.users (
      id uuid primary key,
      instance_id uuid,
      aud text,
      role text,
      email text,
      email_confirmed_at timestamptz,
      created_at timestamptz,
      updated_at timestamptz
    );
    create or replace function auth.uid() returns uuid language sql as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    create table public.profiles (
      id uuid primary key,
      role text not null,
      account_status text not null,
      display_name text,
      date_of_birth date,
      verification_status text,
      is_test_account boolean not null default false
    );
    create table public.guardian_links (
      id uuid primary key,
      teen_user_id uuid not null,
      guardian_user_id uuid,
      status text not null,
      initiated_by uuid not null,
      teen_consent_at timestamptz,
      guardian_consent_at timestamptz,
      revoked_by uuid,
      revoked_at timestamptz
    );
    create table public.verification_cases (
      id uuid primary key default gen_random_uuid(),
      user_id uuid not null,
      verification_type text not null,
      status text not null,
      expires_at timestamptz
    );
    create table public.jobs (
      id uuid primary key,
      poster_id uuid,
      category text,
      status text,
      updated_at timestamptz default now()
    );
    create table public.job_contracts (
      id uuid primary key,
      job_id uuid,
      application_id uuid,
      teen_id uuid,
      adult_id uuid,
      status text,
      active_version_id uuid,
      closed_at timestamptz
    );
    create table public.job_contract_versions (id uuid primary key);
    create table private.stripe_runtime_controls (
      singleton boolean primary key default true,
      mode text not null default 'disabled',
      currency_code text not null default 'USD',
      service_fee_cents integer not null default 297,
      payments_enabled boolean not null default false,
      connected_onboarding_enabled boolean not null default false,
      job_funding_enabled boolean not null default false,
      transfers_enabled boolean not null default false,
      refunds_enabled boolean not null default false,
      live_mode_enabled boolean not null default false,
      live_owner_approved boolean not null default false,
      connected_accounts_approved boolean not null default false,
      payouts_approved boolean not null default false,
      updated_at timestamptz not null default now()
    );
    insert into private.stripe_runtime_controls(singleton) values (true);
    create table private.stripe_connected_accounts (
      id uuid primary key default gen_random_uuid(),
      user_id uuid not null,
      environment text not null,
      provider_account_id text not null,
      onboarding_status text not null default 'pending',
      details_submitted boolean not null default false,
      charges_enabled boolean not null default false,
      payouts_enabled boolean not null default false,
      transfers_capability_status text not null default 'inactive',
      requirements_status text not null default 'unknown',
      country text,
      default_currency text,
      last_synchronized_at timestamptz,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      unique (user_id, environment),
      unique (environment, provider_account_id)
    );
    create table private.stripe_customers (
      id uuid primary key default gen_random_uuid(),
      user_id uuid not null,
      environment text not null,
      provider_customer_id text not null
    );
    create table private.stripe_payment_intents (
      id uuid primary key default gen_random_uuid(),
      assignment_id uuid not null,
      payer_id uuid not null,
      payee_id uuid not null,
      environment text not null
    );
    create table private.stripe_webhook_events (
      id uuid primary key default gen_random_uuid(),
      environment text not null,
      provider_event_id text not null,
      event_type text not null,
      provider_created_at timestamptz,
      payload_sha256 text not null,
      signature_verified boolean not null default true,
      processing_status text not null default 'received',
      safe_failure_code text,
      lease_epoch bigint not null default 0,
      lease_token uuid,
      lease_expires_at timestamptz,
      attempt_count integer not null default 0,
      received_at timestamptz not null default now(),
      processed_at timestamptz,
      unique (environment, provider_event_id)
    );
    create or replace function private.require_stripe_service_role() returns void
    language plpgsql as $$
    begin
      if current_setting('request.jwt.claim.role', true) is distinct from 'service_role'
         and current_user <> 'postgres' then
        raise exception 'stripe_service_role_required' using errcode = '42501';
      end if;
    end $$;
  `);

  const files = [
    "supabase/production-baseline-migrations/20261223170000_stripe_marketplace_schema_port_v1.sql",
    "supabase/production-baseline-migrations/20261223170500_stripe_webhook_observation_v3_port.sql",
    "supabase/production-baseline-migrations/20261223171000_stripe_guardian_owned_connect_v1.sql",
    "supabase/production-baseline-migrations/20261223174000_stripe_reversals_disputes_reconciliation_age18.sql",
  ];
  for (const file of files) psqlFile(db, join(root, file));
  // Match the hosted test-project posture used by the original 42 adversarial
  // cases: sandbox mode, live flags still false. Individual tests then toggle
  // onboarding controls inside the rolled-back transaction.
  psql(db, `
    update private.stripe_runtime_controls
       set mode = 'sandbox',
           live_mode_enabled = false,
           stripe_live_mode_enabled = false,
           live_owner_approved = false
     where singleton;
  `);

  const dir = mkdtempSync(join(tmpdir(), "mort-stripe-"));
  const adversarial = readFileSync(
    join(root, "supabase/production-baseline-tests/dryrun/stripe_guardian_connect_adversarial_test.sql"),
    "utf8",
  );
  const completion = readFileSync(
    join(root, "supabase/production-baseline-tests/dryrun/stripe_completion_adversarial_test.sql"),
    "utf8",
  );
  const replay = readFileSync(
    join(root, "supabase/production-baseline-tests/dryrun/stripe_webhook_replay_test.sql"),
    "utf8",
  );
  const wrapper = join(dir, "run.sql");
  writeFileSync(wrapper, `begin;\n${adversarial}\n${completion}\n${replay}\nrollback;\n`);
  const output = psqlFile(db, wrapper);
  process.stdout.write(output);
  const fails = [...output.matchAll(/\|\s+FAIL[^\n]*/g)];
  const passes = [...output.matchAll(/\|\s+pass\s*$/gm)];
  console.error(`SQL assertions: ${passes.length} pass, ${fails.length} fail`);
  if (fails.length) {
    throw new Error(`SQL adversarial failures:\n${fails.join("\n")}`);
  }
} finally {
  spawnSync("psql", ["-d", "postgres", "-c", `drop database if exists ${db}`], { encoding: "utf8" });
}
