#!/usr/bin/env node
// Local PostgreSQL only. Never accepts a hosted database URL.
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const db = `mort_pass2_${Date.now()}`;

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

function asPostgresFile(database, file) {
  const sql = readFileSync(file, "utf8");
  const result = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-d", database, "-v", "ON_ERROR_STOP=1", "-X"],
    { encoding: "utf8", input: sql },
  );
  if (result.status !== 0) {
    throw new Error(`Failed ${file}\n${result.stderr || result.stdout}`);
  }
  return result.stdout;
}

asPostgres("postgres", `create database ${db}`);
try {
  asPostgres(db, `
    create schema if not exists auth;
    create schema if not exists private;
    create schema if not exists extensions;
    create extension if not exists pgcrypto with schema extensions;
    do $$ begin create role anon; exception when duplicate_object then null; end $$;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    do $$ begin create role service_role; exception when duplicate_object then null; end $$;
    grant usage on schema private, public, extensions to service_role, authenticated, anon;
    create table auth.users (id uuid primary key);
    create or replace function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    do $$ begin
      create type public.mort_role as enum ('pending','teen','adult','admin','moderator','guardian');
    exception when duplicate_object then null; end $$;
    create table public.profiles (
      id uuid primary key,
      role public.mort_role not null,
      account_status text not null default 'active',
      date_of_birth date,
      verification_status text
    );
    create table private.user_roles (
      user_id uuid not null,
      role public.mort_role not null
    );
    create or replace function private.has_staff_role(required_roles public.mort_role[])
    returns boolean language sql stable security definer set search_path = '' as $$
      select exists (
        select 1 from private.user_roles role_row
        where role_row.user_id = auth.uid()
          and role_row.role = any(required_roles)
      );
    $$;
    create table private.stripe_runtime_controls (
      singleton boolean primary key default true,
      mode text not null default 'sandbox',
      connected_onboarding_enabled boolean not null default false,
      payouts_approved boolean not null default false
    );
    insert into private.stripe_runtime_controls(singleton) values (true);
    create table private.stripe_connected_accounts (
      id uuid primary key default gen_random_uuid(),
      user_id uuid not null,
      environment text not null,
      provider_account_id text not null,
      onboarding_status text not null default 'pending',
      details_submitted boolean not null default false,
      payouts_enabled boolean not null default false,
      transfers_capability_status text not null default 'inactive',
      requirements_status text not null default 'unknown'
    );
    create table private.stripe_guardian_payment_authorizations (
      id uuid primary key default gen_random_uuid(),
      teen_user_id uuid not null,
      guardian_user_id uuid not null,
      environment text not null,
      status text not null,
      revoked_at timestamptz
    );
    create table private.stripe_guardian_recipient_mappings (
      id uuid primary key default gen_random_uuid(),
      teen_user_id uuid not null,
      guardian_user_id uuid not null,
      connected_account_id uuid not null,
      authorization_id uuid not null,
      environment text not null,
      status text not null,
      revoked_at timestamptz
    );
    create table private.stripe_webhook_events (
      id uuid primary key default gen_random_uuid(),
      environment text not null,
      processing_status text not null default 'received',
      safe_failure_code text,
      lease_token uuid,
      lease_expires_at timestamptz,
      processing_lease_token uuid,
      processing_lease_until timestamptz,
      processed_at timestamptz
    );
    create table private.stripe_financial_audit_events (
      id uuid primary key default gen_random_uuid(),
      actor_id uuid,
      environment text,
      event_type text not null,
      subject_type text not null,
      subject_id uuid,
      field_names text[] not null default '{}'
    );
    create or replace function private.require_stripe_service_role() returns void
    language plpgsql as $$
    begin
      if current_setting('request.jwt.claim.role', true) is distinct from 'service_role'
         and current_user <> 'postgres' then
        raise exception 'stripe_service_role_required' using errcode = '42501';
      end if;
    end $$;
    create or replace function private.stripe_environment_for_mode(p_mode text)
    returns text language sql immutable as $$
      select case p_mode when 'sandbox' then 'test' when 'live' then 'live' else null end
    $$;
    create table public.job_payment_obligations (
      id uuid primary key default gen_random_uuid(),
      amount_cents integer,
      status text
    );
    create table public.payment_disputes (
      id uuid primary key default gen_random_uuid(),
      contract_id uuid,
      status text
    );
    create table public.payment_dispute_decisions (id uuid primary key default gen_random_uuid());
    create table public.payment_dispute_timeline (
      id uuid primary key default gen_random_uuid(),
      dispute_id uuid,
      actor_id uuid,
      event_type text,
      event_summary text
    );
  `);

  asPostgresFile(
    db,
    join(root, "supabase/production-baseline-migrations/20261223233000_pass2_stripe_schedule_payout_and_dispute_contract.sql"),
  );

  const teen = "11111111-1111-4111-8111-111111111111";
  const guardian = "22222222-2222-4222-8222-222222222222";
  const staff = "33333333-3333-4333-8333-333333333333";
  const outsider = "44444444-4444-4444-8444-444444444444";
  const obligation = "55555555-5555-4555-8555-555555555555";
  const dispute = "66666666-6666-4666-8666-666666666666";
  const account = "77777777-7777-4777-8777-777777777777";
  const authz = "88888888-8888-4888-8888-888888888888";

  asPostgres(db, `
    insert into auth.users(id) values ('${teen}'), ('${guardian}'), ('${staff}'), ('${outsider}');
    insert into public.profiles(id, role) values
      ('${teen}', 'teen'), ('${guardian}', 'guardian'), ('${staff}', 'admin'), ('${outsider}', 'adult');
    insert into private.user_roles(user_id, role) values ('${staff}', 'admin');
    insert into private.stripe_connected_accounts(
      id, user_id, environment, provider_account_id, onboarding_status, details_submitted, payouts_enabled
    ) values ('${account}', '${guardian}', 'test', 'acct_guardianpass2', 'complete', true, true);
    insert into private.stripe_guardian_payment_authorizations(
      id, teen_user_id, guardian_user_id, environment, status
    ) values ('${authz}', '${teen}', '${guardian}', 'test', 'active');
    insert into private.stripe_guardian_recipient_mappings(
      teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
    ) values ('${teen}', '${guardian}', '${account}', '${authz}', 'test', 'active');
    insert into public.job_payment_obligations(id, amount_cents, status)
      values ('${obligation}', 2500, 'pending_release');
    insert into public.payment_disputes(id, obligation_id, poster_id, worker_id, status)
      values ('${dispute}', '${obligation}', '${outsider}', '${teen}', 'open_private_review');
    insert into private.stripe_webhook_events(
      environment, processing_status, processing_lease_token, processing_lease_until
    ) values ('test', 'processing', gen_random_uuid(), clock_timestamp() - interval '5 minutes');
  `);

  const teenStatus = asPostgres(db, `
    select set_config('request.jwt.claim.sub', '${teen}', false);
    select public.get_my_stripe_payout_status();
  `);
  if (!teenStatus.includes('"connected": true') || !teenStatus.includes('"account_owner": "guardian"')) {
    throw new Error(`teen payout status did not resolve guardian account:\n${teenStatus}`);
  }
  if (teenStatus.includes("acct_guardianpass2")) {
    throw new Error("teen payout status leaked provider account id");
  }

  const outsiderReview = asPostgres(db, `
    select set_config('request.jwt.claim.sub', '${outsider}', false);
    select public.review_payment_dispute(
      '${dispute}', 'recommend_payment', 'The submitted evidence supports recommending payment.', null, false, 'block_new_job_publication', null
    );
  `);
  if (!outsiderReview.includes("assigned_ready_reviewer_required")) {
    throw new Error(`outsider dispute review was not denied:\n${outsiderReview}`);
  }

  const staffReview = asPostgres(db, `
    select set_config('request.jwt.claim.sub', '${staff}', false);
    select public.review_payment_dispute(
      '${dispute}', 'recommend_payment', 'The submitted evidence supports recommending payment.', null, false, 'block_new_job_publication', null
    );
  `);
  if (!staffReview.includes('"ok": true') || !staffReview.includes("resolved_payment_recommended")) {
    throw new Error(`staff dispute review failed:\n${staffReview}`);
  }

  const recovered = asPostgres(db, `
    select set_config('request.jwt.claim.role', 'service_role', false);
    select public.stripe_server_recover_stuck_webhook_leases_v1('test');
  `);
  if (!recovered.includes('"recovered_count": 1')) {
    throw new Error(`stuck lease recovery failed:\n${recovered}`);
  }

  const gated = asPostgres(db, `select private.stripe_reconciliation_schedule_tick();`);
  if (!gated.includes("reconciliation_schedule_disabled")) {
    throw new Error(`schedule tick was not fail-closed while disabled:\n${gated}`);
  }

  console.log("PASS pass2 contract SQL: guardian payout visibility, staff dispute review, lease recovery, disabled schedule");
} finally {
  spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", `drop database if exists ${db}`], {
    encoding: "utf8",
  });
}
