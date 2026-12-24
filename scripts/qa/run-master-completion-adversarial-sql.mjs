#!/usr/bin/env node
// Local PostgreSQL only. Never accepts a hosted database URL.
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const db = `mort_master_adv_${Date.now()}`;

function run(database, args) {
  const result = spawnSync("psql", ["-d", database, "-v", "ON_ERROR_STOP=1", "-X", ...args], {
    encoding: "utf8",
    env: { ...process.env, PGHOST: process.env.PGHOST ?? "/var/run/postgresql" },
  });
  if (result.status !== 0) {
    throw new Error(result.stderr || result.stdout || `psql failed on ${database}`);
  }
  return result.stdout;
}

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
    do $$ begin create role anon; exception when duplicate_object then null; end $$;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    do $$ begin create role service_role; exception when duplicate_object then null; end $$;
    create extension if not exists pgcrypto;
    create or replace function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    do $$ begin
      create type public.mort_role as enum ('pending','teen','adult','admin','moderator','guardian');
    exception when duplicate_object then null; end $$;
    create table public.profiles (
      id uuid primary key,
      role public.mort_role not null,
      account_status text not null,
      display_name text,
      date_of_birth date,
      blocked_until timestamptz,
      guardian_paused boolean not null default false,
      guardian_paused_at timestamptz,
      guardian_paused_by uuid,
      updated_at timestamptz default now()
    );
    create table private.user_roles (
      user_id uuid not null,
      role public.mort_role not null,
      primary key (user_id, role)
    );
    create table public.guardian_links (
      id uuid primary key,
      teen_user_id uuid not null,
      guardian_user_id uuid,
      status text not null,
      initiated_by uuid not null,
      teen_consent_at timestamptz,
      guardian_consent_at timestamptz
    );
    create table public.safety_reports (
      id uuid primary key,
      reporter_id uuid not null,
      reported_user_id uuid,
      job_id uuid,
      message_id uuid,
      category text not null,
      description text not null,
      status text not null default 'open',
      severity text not null default 'normal',
      assigned_to uuid,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      resolved_at timestamptz,
      application_id uuid,
      target_review_id uuid,
      immediate_danger boolean not null default false
    );
    create table public.verification_cases (
      id uuid primary key,
      user_id uuid not null,
      verification_type text not null,
      status text not null,
      provider text,
      submitted_at timestamptz,
      reviewed_at timestamptz,
      expires_at timestamptz
    );
    create table public.admin_audit_log (
      id bigint generated always as identity primary key,
      actor_id uuid,
      action text not null,
      target_type text not null,
      target_id text,
      reason text,
      metadata jsonb not null default '{}'::jsonb,
      created_at timestamptz not null default now()
    );
    create or replace function private.has_staff_role(required_roles public.mort_role[])
    returns boolean language sql stable security definer set search_path = '' as $$
      select exists (
        select 1
        from private.user_roles ur
        join public.profiles profile on profile.id = ur.user_id
        where (select auth.uid()) is not null
          and ur.user_id = (select auth.uid())
          and ur.role = any(required_roles)
          and profile.account_status = 'active'
          and (profile.blocked_until is null or profile.blocked_until < now())
      );
    $$;
    create or replace function public.mort_set_guardian_pause_v1(p_teen_id uuid, p_paused boolean)
    returns jsonb language plpgsql security definer set search_path = '' as $$
    declare
      v_user uuid := auth.uid();
      v_target_role public.mort_role;
    begin
      if v_user is null or not exists (
        select 1 from public.profiles where id = v_user and account_status = 'active'
      ) then
        return jsonb_build_object('ok', false, 'code', 'active_account_required');
      end if;
      if not private.has_staff_role(array['admin']::public.mort_role[]) and not exists (
        select 1 from public.guardian_links gl
        where gl.guardian_user_id = v_user
          and gl.teen_user_id = p_teen_id
          and gl.status = 'active'
          and gl.teen_consent_at is not null
          and gl.guardian_consent_at is not null
      ) then
        return jsonb_build_object('ok', false, 'code', 'active_guardian_link_required');
      end if;
      select role into v_target_role from public.profiles where id = p_teen_id;
      if v_target_role is distinct from 'teen'::public.mort_role then
        return jsonb_build_object('ok', false, 'code', 'target_must_be_teen');
      end if;
      update public.profiles
      set guardian_paused = p_paused,
          guardian_paused_at = now(),
          guardian_paused_by = v_user,
          updated_at = now()
      where id = p_teen_id;
      return jsonb_build_object('ok', true, 'paused', p_paused);
    end;
    $$;
  `);
  asPostgresFile(
    db,
    join(root, "supabase/production-baseline-migrations/20261223201000_staff_ops_and_guardian_pause_compat.sql"),
  );
  asPostgresFile(
    db,
    join(root, "supabase/production-baseline-tests/master_completion_adversarial.test.sql"),
  );
  console.log("[master-completion-adversarial] PASS");
} finally {
  asPostgres("postgres", `drop database if exists ${db}`);
}
