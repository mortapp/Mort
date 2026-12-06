import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const decision = read('docs/payments/MORT_STRIPE_GUARDIAN_OWNED_CONNECT_DECISION_2026-12-04.md');
const onboarding = read('docs/payments/MORT_STRIPE_CONNECTED_ONBOARDING.md');
const architecture = read('docs/payments/MORT_STRIPE_CONNECT_ARCHITECTURE.md');
const migration = read('supabase/migrations/20261205133200_stripe_guardian_owned_connect_v1.sql');
const guardianInviteMigration = read('supabase/migrations/20261101004000_guardian_invite_codes_table.sql');
const createAccount = read('supabase/functions/stripe-create-connected-account/index.ts');
const onboardingLink = read('supabase/functions/stripe-create-onboarding-link/index.ts');
const accountStatus = read('supabase/functions/stripe-get-connected-account-status/index.ts');
const webhookObservation = read('supabase/functions/stripe-webhook/observation.ts');
const repository = read('flutter_mort/lib/data/repositories/stripe_marketplace_repository.dart');
const screens = read('flutter_mort/lib/features/payments/stripe_marketplace_screens.dart');
const router = read('flutter_mort/lib/core/routing/app_router.dart');

test('guardian-owned Connect decision separates payment consent from optional Guardian Mode', () => {
  assert.match(decision, /payment-specific authorization/i);
  assert.match(decision, /must not be repurposed/i);
  assert.match(decision, /Guardian Mode link is not payment consent/i);
  assert.match(decision, /guardian_user_id/i);
  assert.match(decision, /teen-to-guardian recipient mapping/i);
});

test('legacy teen-owned onboarding documentation is explicitly superseded', () => {
  assert.match(onboarding, /Superseded for new account creation/i);
  assert.match(onboarding, /do not provision a teen-owned connected account/i);
  assert.match(architecture, /not the target for new onboarding/i);
  assert.match(architecture, /legally guardian-owned connected account/i);
});

test('payment authorization is separate, private, revocable, and mutually consented', () => {
  assert.match(migration, /create table private\.stripe_guardian_payment_authorizations/i);
  assert.match(migration, /create table private\.stripe_guardian_recipient_mappings/i);
  assert.match(migration, /teen_consent_text_sha256 text not null/i);
  assert.match(migration, /guardian_consent_text_sha256 text/i);
  assert.match(migration, /char_length\(teen_consent_text_sha256\) = 64/i);
  assert.match(migration, /char_length\(guardian_consent_text_sha256\) = 64/i);
  assert.match(migration, /teen_consent_text_sha256, status, teen_requested_at/i);
  assert.match(migration, /guardian_consent_text_sha256 = encode\(extensions\.digest/i);
  assert.match(migration, /create unique index stripe_guardian_payment_auth_pending_version/i);
  assert.match(migration, /payment_auth\.guardian_consent_text_sha256 is not null/i);
  assert.match(migration, /link\.status = 'active'/i);
  assert.match(migration, /recipient_ready/i);
  assert.match(migration, /I am asking my linked guardian to set up a Stripe connected account/i);
  assert.match(migration, /status text not null default 'teen_requested'/i);
  assert.match(migration, /create unique index stripe_guardian_payment_auth_pending_version/i);
  assert.match(migration, /where status in \('teen_requested','active'\)/i);
  assert.match(migration, /I confirm I am \{teen_name\}’s legal guardian and at least 18 years old/i);
  assert.match(migration, /alter table private\.stripe_guardian_payment_authorizations force row level security/i);
  assert.match(migration, /alter table private\.stripe_guardian_recipient_mappings force row level security/i);
  assert.match(migration, /public\.guardian_links/i);
  assert.match(migration, /guardian_link_base_table_required/i);
  assert.match(migration, /link_table\.relkind in \('r','p'\)/i);
  assert.match(migration, /connection_table\.relkind in \('r','p'\)/i);
  assert.match(migration, /references %s\(id\) on delete restrict/i);
  assert.match(guardianInviteMigration, /guardian_link_base_table_required/i);
  assert.match(guardianInviteMigration, /references %s\(id\) on delete cascade/i);
  assert.match(migration, /teen_consent_at is not null/i);
  assert.match(migration, /guardian_consent_at is not null/i);
  assert.match(migration, /public\.request_stripe_guardian_payment_setup/i);
  assert.match(migration, /public\.accept_stripe_guardian_payment_setup/i);
  assert.match(migration, /public\.revoke_stripe_guardian_payment_setup/i);
  assert.match(migration, /payment_specific_guardian_consent_required/i);
  assert.match(migration, /guardian_payment_setup_revoked/i);
});

test('guardian must be an active verified adult before acceptance or account preparation', () => {
  assert.match(migration, /guardian\.role <> 'guardian'/i);
  assert.ok(migration.includes("guardian.date_of_birth > (current_date - interval '18 years')"));
  assert.match(migration, /guardian\.verification_status <> 'approved'/i);
  assert.ok(migration.includes("verification_type = 'identity'"));
  assert.ok(migration.includes("verification_type = 'age'"));
  assert.match(migration, /verification\.status = 'verified'/i);
  assert.ok(migration.includes('public.verification_cases'));
  assert.match(migration, /verified_guardian_identity_required/i);
});

test('Stripe account is owned by the guardian, never provisioned from teen identity', () => {
  assert.match(migration, /values \(\s*p_guardian_user_id, p_environment, p_provider_account_id/i);
  assert.match(migration, /connected\.user_id = mapping\.guardian_user_id/i);
  assert.match(migration, /guardian_multi_teen_account_mapping_not_approved/i);
  assert.match(createAccount, /type: "express"/);
  assert.match(createAccount, /business_type: "individual"/);
  assert.match(createAccount, /email: context\.user\.email/);
  assert.match(createAccount, /context\.user\.email_confirmed_at/);
  assert.match(createAccount, /settings: \{ payouts: \{ schedule: \{ interval: "manual" \} \} \}/);
  assert.match(createAccount, /p_guardian_user_id: context\.user\.id/);
  assert.match(createAccount, /p_teen_user_id: teenId/);
  assert.doesNotMatch(createAccount, /v2\.core\.accounts\.create/);
  assert.match(createAccount, /stripeRuntime\.mode !== "sandbox"/);
});

test('onboarding and account status are guardian-authenticated and teen-scoped', () => {
  assert.match(onboardingLink, /p_guardian_user_id: context\.user\.id/);
  assert.match(onboardingLink, /p_teen_user_id: teenId/);
  assert.match(onboardingLink, /stripe\.accountLinks\.create/);
  assert.match(onboardingLink, /p_user_id: context\.user\.id/);
  assert.match(accountStatus, /p_guardian_user_id: context\.user\.id/);
  assert.match(accountStatus, /p_teen_user_id: teenId/);
  assert.match(accountStatus, /stripeRuntime\.stripe\.accounts\.retrieve/);
  assert.match(webhookObservation, /stripe\.accounts\.retrieve\(id\)/);
});

test('all server transfer preparations resolve through an active guardian recipient mapping', () => {
  assert.match(migration, /private\.stripe_connected_account_for_teen/i);
  assert.match(migration, /authorization\.status = 'active'/i);
  assert.match(migration, /link\.status = 'active'/i);
  assert.match(migration, /public\.stripe_server_prepare_transfer/i);
  assert.match(migration, /account := private\.stripe_connected_account_for_teen\(contract\.teen_id, p_environment\)/i);
  assert.match(migration, /account := private\.stripe_connected_account_for_teen\(payment\.teen_id, p_environment\)/i);
  assert.match(migration, /account := private\.stripe_connected_account_for_teen\(tip\.worker_id, p_environment\)/i);
  assert.match(migration, /v_account := private\.stripe_connected_account_for_teen\(v_contract\.teen_id, v_environment\)/i);
  assert.match(migration, /v_account := private\.stripe_connected_account_for_teen\(v_payment\.teen_id, p_environment\)/i);
});

test('settlement and tip transfer preparation require explicit payout approval and safe mode gates', () => {
  const bodyFor = (name) => {
    const start = migration.indexOf(`create or replace function public.${name}(`);
    assert.ok(start >= 0, `missing ${name}`);
    const as = migration.indexOf('as ' + ';
    const end = migration.indexOf(';
    assert.ok(as > start && end > as, `could not isolate ${name}`);
    return migration.slice(start, end);
  };
  for (const name of [
    'stripe_server_prepare_settlement_transfer_v1',
    'stripe_server_prepare_tip_transfer_v1',
  ]) {
    const body = bodyFor(name);
    assert.match(body, /perform private\.require_stripe_service_role\(\)/i);
    assert.match(body, /p_environment is distinct from private\.stripe_environment_for_mode\(control\.mode\)/i);
    assert.match(body, /not control\.stripe_transfers_enabled or not control\.payouts_approved/i);
    assert.match(body, /p_environment = 'live'[\s\S]*?not control\.stripe_live_mode_enabled or not control\.live_owner_approved/i);
    assert.match(body, /p_environment = 'test'[\s\S]*?not control\.sandbox_provider_qa_approved/i);
    assert.match(body, /sandbox_provider_qa_not_approved/i);
  }
  const settlement = bodyFor('stripe_server_prepare_settlement_transfer_v1');
  assert.match(settlement, /invalid_transfer_eligibility_path/i);
});
.repeat(2), start);
    const end = migration.indexOf('$;', as + 5);
    assert.ok(as > start && end > as, `could not isolate ${name}`);
    return migration.slice(start, end);
  };
  for (const name of [
    'stripe_server_prepare_settlement_transfer_v1',
    'stripe_server_prepare_tip_transfer_v1',
  ]) {
    const body = bodyFor(name);
    assert.match(body, /perform private\.require_stripe_service_role\(\)/i);
    assert.match(body, /p_environment is distinct from private\.stripe_environment_for_mode\(control\.mode\)/i);
    assert.match(body, /not control\.stripe_transfers_enabled or not control\.payouts_approved/i);
    assert.match(body, /p_environment = 'live'[\s\S]*?not control\.stripe_live_mode_enabled or not control\.live_owner_approved/i);
    assert.match(body, /p_environment = 'test'[\s\S]*?not control\.sandbox_provider_qa_approved/i);
    assert.match(body, /sandbox_provider_qa_not_approved/i);
  }
  const settlement = bodyFor('stripe_server_prepare_settlement_transfer_v1');
  assert.match(settlement, /invalid_transfer_eligibility_path/i);
});
.repeat(2) + ';', as + 5);
    assert.ok(as > start && end > as, `could not isolate ${name}`);
    return migration.slice(start, end);
  };
  for (const name of [
    'stripe_server_prepare_settlement_transfer_v1',
    'stripe_server_prepare_tip_transfer_v1',
  ]) {
    const body = bodyFor(name);
    assert.match(body, /perform private\.require_stripe_service_role\(\)/i);
    assert.match(body, /p_environment is distinct from private\.stripe_environment_for_mode\(control\.mode\)/i);
    assert.match(body, /not control\.stripe_transfers_enabled or not control\.payouts_approved/i);
    assert.match(body, /p_environment = 'live'[\s\S]*?not control\.stripe_live_mode_enabled or not control\.live_owner_approved/i);
    assert.match(body, /p_environment = 'test'[\s\S]*?not control\.sandbox_provider_qa_approved/i);
    assert.match(body, /sandbox_provider_qa_not_approved/i);
  }
  const settlement = bodyFor('stripe_server_prepare_settlement_transfer_v1');
  assert.match(settlement, /invalid_transfer_eligibility_path/i);
});
.repeat(2), start);
    const end = migration.indexOf('$;', as + 5);
    assert.ok(as > start && end > as, `could not isolate ${name}`);
    return migration.slice(start, end);
  };
  for (const name of [
    'stripe_server_prepare_settlement_transfer_v1',
    'stripe_server_prepare_tip_transfer_v1',
  ]) {
    const body = bodyFor(name);
    assert.match(body, /perform private\.require_stripe_service_role\(\)/i);
    assert.match(body, /p_environment is distinct from private\.stripe_environment_for_mode\(control\.mode\)/i);
    assert.match(body, /not control\.stripe_transfers_enabled or not control\.payouts_approved/i);
    assert.match(body, /p_environment = 'live'[\s\S]*?not control\.stripe_live_mode_enabled or not control\.live_owner_approved/i);
    assert.match(body, /p_environment = 'test'[\s\S]*?not control\.sandbox_provider_qa_approved/i);
    assert.match(body, /sandbox_provider_qa_not_approved/i);
  }
  const settlement = bodyFor('stripe_server_prepare_settlement_transfer_v1');
  assert.match(settlement, /invalid_transfer_eligibility_path/i);
});

test('teen requests setup; guardian accepts and opens Stripe onboarding in Flutter', () => {
  assert.match(repository, /requestGuardianPaymentSetup/);
  assert.match(repository, /acceptGuardianPaymentSetup/);
  assert.match(repository, /get_my_stripe_recipient_status/);
  assert.match(screens, /class GuardianStripePaymentSetupScreen/);
  assert.match(screens, /Review and authorize/);
  assert.match(screens, /createConnectedAccount\(teenId: teenId\)/);
  assert.match(screens, /requestGuardianPaymentSetup\(guardianLinkId\)/);
  assert.match(screens, /Future<bool> _confirmTeenPaymentSetup\(\)/);
  assert.match(screens, /I am asking my linked guardian to set up a Stripe connected account/i);
  assert.match(screens, /Send request/);
  assert.match(router, /'\/guardian\/stripe-payment-setup'/);
  assert.match(router, /const GuardianStripePaymentSetupScreen\(\)/);
});

test('Connect remains sandbox-only and live controls are not enabled by this migration', () => {
  assert.match(createAccount, /stripeRuntime\.mode !== "sandbox"/);
  assert.match(onboardingLink, /stripeRuntime\.mode !== "sandbox"/);
  assert.match(accountStatus, /stripeRuntime\.mode !== "sandbox"/);
  assert.match(migration, /not control\.stripe_live_mode_enabled or not control\.live_owner_approved/i);
  assert.match(decision, /Do not deploy migrations or Edge Functions/i);
});

test('funds held in the platform balance are not described as escrow', () => {
  assert.match(decision, /Funds held in a platform Stripe balance are not escrow/i);
  assert.match(decision, /Transfer destination is resolved server-side/i);
  assert.match(decision, /Manual payouts are a payout scheduling control only/i);
});
