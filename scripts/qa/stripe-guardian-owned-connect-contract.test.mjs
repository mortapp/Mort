import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const decision = read('docs/payments/MORT_STRIPE_GUARDIAN_OWNED_CONNECT_DECISION_2026-12-04.md');
const onboarding = read('docs/payments/MORT_STRIPE_CONNECTED_ONBOARDING.md');
const architecture = read('docs/payments/MORT_STRIPE_CONNECT_ARCHITECTURE.md');
const createAccount = read('supabase/functions/stripe-create-connected-account/index.ts');
const onboardingLink = read('supabase/functions/stripe-create-onboarding-link/index.ts');
const prepareRpc = read('supabase/migrations/20261124005711_use_canonical_mort_age_band_for_stripe_connect.sql');

test('guardian-owned Connect decision separates payment consent from optional Guardian Mode', () => {
  assert.match(decision, /payment-specific authorization/i);
  assert.match(decision, /must not be repurposed/i);
  assert.match(decision, /Guardian Mode link is not payment authorization/i);
  assert.match(decision, /guardian_user_id/i);
  assert.match(decision, /connected-account legal owner MORT user ID/i);
  assert.match(decision, /teen-to-guardian recipient mapping/i);
});

test('new onboarding documentation supersedes teen-owned connected-account creation', () => {
  assert.match(onboarding, /Superseded for new account creation/i);
  assert.match(onboarding, /do not provision a teen-owned connected account/i);
  assert.match(architecture, /not the target for new onboarding/i);
  assert.match(architecture, /legally guardian-owned connected account/i);
});

test('existing account creation and onboarding remain sandbox-only', () => {
  assert.match(createAccount, /MORT_STRIPE_MODE.*!== "sandbox"/);
  assert.match(createAccount, /STRIPE_TEST_SECRET_KEY/);
  assert.match(createAccount, /sk_test_/);
  assert.match(createAccount, /sandbox_test_account_required/);
  assert.match(onboardingLink, /MORT_STRIPE_MODE.*!== "sandbox"/);
  assert.match(onboardingLink, /STRIPE_TEST_SECRET_KEY/);
  assert.match(onboardingLink, /sk_test_/);
  assert.match(onboardingLink, /sandbox_test_account_required/);
});

test('legacy sandbox preparation only accepts synthetic teen fixtures and is not guardian-owner ready', () => {
  assert.match(prepareRpc, /profile\.role <> 'teen'/);
  assert.match(prepareRpc, /lower\(split_part\(u\.email, '@', 2\)\) = 'qa\.mortapp\.org'/);
  assert.match(decision, /current PR #148 implementation proposal provisions an Accounts v2 recipient account for a synthetic teen QA profile/i);
  assert.match(decision, /must be redesigned before the new model can be used/i);
});

test('funds holding is never described as escrow and transfer remains server-authoritative', () => {
  assert.match(decision, /Funds held in a platform Stripe balance are not escrow/i);
  assert.match(decision, /Transfer destination is resolved server-side/i);
  assert.match(decision, /Transfer amount and fee derive from immutable server-side ledger records/i);
  assert.match(decision, /Manual payouts are a payout scheduling control only/i);
});
