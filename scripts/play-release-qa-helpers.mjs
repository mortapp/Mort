import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { createClient } from '@supabase/supabase-js';

export const root = resolve(import.meta.dirname, '..');
export const projectUrl = 'https://jxbnrkasktbhtiujkhay.supabase.co';
const deletedProjectRef = 'rakjydmgwwgtdislanbt';

export function resolveQaSupabaseUrl() {
  const url = required('EXPO_PUBLIC_SUPABASE_URL');
  if (url.includes(deletedProjectRef)) {
    throw new Error('QA refuses the deleted Supabase project.');
  }
  if (process.env.MORT_QA_TARGET === 'local') {
    const host = new URL(url).hostname;
    if (!['localhost', '127.0.0.1'].includes(host)) {
      throw new Error('Local QA must target localhost or 127.0.0.1.');
    }
    return url;
  }
  if (url !== projectUrl) {
    throw new Error('QA points to the wrong Supabase project.');
  }
  return url;
}

export function read(relative) {
  return readFileSync(resolve(root, relative), 'utf8');
}

export function assert(condition, message) {
  if (!condition) throw new Error(message);
}

export function pass(scope, message) {
  process.stdout.write(`[${scope}] PASS: ${message}\n`);
}

export function required(name) {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required environment variable: ${name}`);
  return value;
}

export function anonClient() {
  return createClient(resolveQaSupabaseUrl(), required('EXPO_PUBLIC_SUPABASE_ANON_KEY'), {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export function serviceClient() {
  return createClient(resolveQaSupabaseUrl(), required('SUPABASE_SERVICE_ROLE_KEY'), {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export async function reviewClient(role) {
  const prefix = `PLAY_REVIEW_${role.toUpperCase()}`;
  const client = anonClient();
  const { data, error } = await client.auth.signInWithPassword({
    email: required(`${prefix}_EMAIL`),
    password: required(`${prefix}_PASSWORD`),
  });
  if (error || !data.user) throw new Error(`Could not authenticate the ${role} review fixture.`);
  return { client, user: data.user };
}
