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
const connectHelper = read('supabase/functions/_shared/stripe_sandbox_connect.ts');
const webhookObservation = read('supabase/functions/stripe-webhook/observation.ts');
const webhookVerification = read('supabase/functions/stripe-webhook/verification.ts');
const repository = read('flutter_mort/lib/data/repositories/stripe_marketplace_repository.dart');
const screens = read('flutter_mort/lib/features/payments/stripe_marketplace_screens.dart');
const router = read('flutter_mort/lib/core/routing/app_router.dart');

test('guardian-owned Connect migration has one authoritative definition per function and schema-aligned consent fields', () => {
  const definitions = [...migration.matchAll(/create or replace function\s+([a-z0-9_.]+)\s*\(/gi)]
    .map((match) => match[1].toLowerCase());
  assert.equal(definitions.length, 18, 'unexpected number of guardian-owned migration functions');
  assert.equal(new Set(definitions).size, definitions.length,
    'duplicate CREATE OR REPLACE definitions can silently overwrite hardened logic');
  assert.equal((migration.match(/create table private\.stripe_guardian_payment_authorizations/gi) ?? []).length, 1);
  assert.equal((migration.match(/create table private\.stripe_guardian_recipient_mappings/gi) ?? []).length, 1);
  assert.match(migration, /teen_consent_text_sha256, status, teen_requested_at/i);
  assert.match(migration, /guardian_consent_text_sha256 = encode\(extensions\.digest/i);
  assert.doesNotMatch(migration, /^\s*consent_text_sha256\s+text\b/im, 'legacy unqualified consent hash column must not be present');
  assert.doesNotMatch(migration, /,\s*\)\s*;/m, 'SQL statements must not contain trailing commas');
});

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
  assert.ok(migration.includes("coalesce(guardian.verification_status::text, '') not in ('verified', 'approved')"));
  assert.doesNotMatch(migration, /verification_status <> 'approved'/i);
  assert.doesNotMatch(migration, /verification_status = 'approved'/i);
  assert.ok(migration.includes("verification_type = 'identity'"));
  assert.ok(migration.includes("verification_type = 'age'"));
  assert.match(migration, /verification\.status = 'verified'/i);
  assert.ok(migration.includes('public.verification_cases'));
  assert.match(migration, /verified_guardian_identity_required/i);
  assert.match(migration, /replace\([\s\S]*?\{teen_name\}[\s\S]*?coalesce\(nullif\(btrim\(teen\.display_name\)/i);
  assert.match(screens, /I confirm I am \$teenName’s legal guardian and at least 18 years old/i);
});

test('Stripe account is owned by the guardian, never provisioned from teen identity', () => {
  assert.match(migration, /values \(\s*p_guardian_user_id, p_environment, p_provider_account_id/i);
  assert.match(migration, /connected\.user_id = mapping\.guardian_user_id/i);
  assert.match(migration, /guardian_multi_teen_account_mapping_not_approved/i);
  assert.match(createAccount, /createSandboxConnectAccount\(/);
  assert.match(createAccount, /p_provider_account_id: accountId/);
  assert.match(createAccount, /context\.user\.email_confirmed_at/);
  assert.match(createAccount, /p_guardian_user_id: context\.user\.id/);
  assert.match(createAccount, /p_teen_user_id: teenId/);
  assert.match(connectHelper, /v2\.core\.accounts\.create/);
  assert.doesNotMatch(createAccount, /stripe\.accounts\.create/);
  assert.match(createAccount, /stripeRuntime\.mode !== "sandbox"/);
  assert.ok(
    createAccount.indexOf('runtime(context, false, true)') <
      createAccount.indexOf('assertUuid(payload.teen_id, "teen_id")'),
    'connected-account creation must fail closed on the Stripe runtime gate before teen_id validation',
  );
  assert.match(createAccount, /stripe_connect_guardian_review_required/);
});

test('onboarding and account status are guardian-authenticated and teen-scoped', () => {
  assert.match(onboardingLink, /p_guardian_user_id: context\.user\.id/);
  assert.match(onboardingLink, /p_teen_user_id: teenId/);
  assert.match(onboardingLink, /createSandboxConnectLink\(/);
  assert.match(onboardingLink, /p_user_id: context\.user\.id/);
  assert.match(accountStatus, /p_guardian_user_id: context\.user\.id/);
  assert.match(accountStatus, /p_teen_user_id: teenId/);
  assert.match(accountStatus, /stripeRuntime\.stripe\.v2\.core\.accounts\.retrieve/);
  assert.match(webhookObservation, /stripe\.accounts\.retrieve\(id\)/);
  assert.match(webhookObservation, /stripe\.v2\.core\.accounts\.retrieve\(id/);
  assert.match(webhookObservation, /targetForV2AccountNotification/);
  assert.match(webhookVerification, /parseEventNotificationAsync/);
  assert.match(webhookVerification, /v2\.core\.account\[configuration\.recipient\]\.capability_status_updated/);
});

test('all server transfer preparations resolve through an active guardian recipient mapping', () => {
  assert.match(migration, /private\.stripe_connected_account_for_teen/i);
  assert.match(migration, /payment_auth\.status = 'active'/i);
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
    const start = migration.indexOf('create or replace function public.' + name + '(');
    assert.ok(start >= 0, 'missing ' + name);
    const dollar = String.fromCharCode(36);
    const as = migration.indexOf('as ' + dollar.repeat(2), start);
    const end = migration.indexOf(dollar.repeat(2) + ';', as + 5);
    assert.ok(as > start && end > as, 'could not isolate ' + name);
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
  assert.match(settlement, /select \* into contract from public\.job_contracts[\s\S]*?payment\.contract_id/i);
  assert.match(settlement, /contract\.status <> 'completed'/i);
  assert.match(settlement, /active_dispute or active_nonpayment_dispute/i);
  assert.match(settlement, /active_dispute_blocks_transfer/i);
  assert.match(settlement, /refund\.status = 'succeeded'[\s\S]*?refund_blocks_transfer/i);

  const tip = bodyFor('stripe_server_prepare_tip_transfer_v1');
  assert.match(tip, /if transfer\.id is not null and transfer\.provider_transfer_id is not null then[\s\S]*?return jsonb_build_object\('ok', true, 'existing', true/i);
  assert.match(tip, /if transfer\.id is not null then[\s\S]*?transfer\.connected_account_id <> account\.id[\s\S]*?recipient_changed_requires_financial_review/i);
  assert.match(
    tip,
    /'amount_cents', transfer\.amount_cents,\s*'currency_code', transfer\.currency_code,\s*'provider_connected_account_id', account\.provider_account_id,\s*'provider_source_charge_id', null, 'idempotency_key', transfer\.idempotency_key/i,
    'pending tip retries must return every value needed by the Stripe create call',
  );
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


test('post-work tip disputes and refunds are persisted independently and block unpaid tip transfers', () => {
  const finishStart = migration.indexOf('create or replace function public.stripe_server_finish_webhook_observation_v3(');
  assert.ok(finishStart >= 0, 'missing webhook observation finalizer override');
  const dollar = String.fromCharCode(36);
  const as = migration.indexOf('as ' + dollar.repeat(2), finishStart);
  const end = migration.indexOf(dollar.repeat(2) + ';', as + 5);
  assert.ok(as > finishStart && end > as, 'could not isolate webhook observation finalizer');
  const finish = migration.slice(finishStart, end);

  assert.match(migration, /create table private\.stripe_tip_disputes/i);
  assert.match(migration, /create table private\.stripe_tip_refunds/i);
  assert.match(migration, /alter table private\.stripe_tip_disputes force row level security/i);
  assert.match(migration, /alter table private\.stripe_tip_refunds force row level security/i);
  assert.match(migration, /revoke all on private\.stripe_tip_disputes from public, anon, authenticated/i);
  assert.match(migration, /revoke all on private\.stripe_tip_refunds from public, anon, authenticated/i);

  assert.match(finish, /if p_observation->>'tip' is not null then[\s\S]*?insert into private\.stripe_tip_disputes/i);
  assert.match(finish, /stripe_tip_dispute_value_or_payment_mismatch/i);
  assert.match(finish, /v_amount is null or v_amount <= 0 or v_amount > v_tip\.amount_cents/i);
  assert.match(finish, /if p_observation->>'tip' is not null then[\s\S]*?insert into private\.stripe_tip_refunds/i);
  assert.match(finish, /stripe_tip_refund_value_or_payment_mismatch/i);

  const tipStart = migration.indexOf('create or replace function public.stripe_server_prepare_tip_transfer_v1(');
  const tipAs = migration.indexOf('as ' + dollar.repeat(2), tipStart);
  const tipEnd = migration.indexOf(dollar.repeat(2) + ';', tipAs + 5);
  assert.ok(tipStart >= 0 && tipAs > tipStart && tipEnd > tipAs, 'missing tip transfer preparation body');
  const tip = migration.slice(tipStart, tipEnd);
  assert.match(tip, /active_tip_dispute_blocks_transfer/i);
  assert.match(tip, /refund\.status in \('pending', 'succeeded'\)[\s\S]*?tip_refund_blocks_transfer/i);
  assert.match(webhookObservation, /tip_dispute_reference_invalid/);
  assert.match(webhookObservation, /tip_refund_reference_invalid/);
  assert.doesNotMatch(webhookObservation, /tip_dispute_reconciliation_required|tip_refund_reconciliation_required/);
  assert.match(finish, /if p_observation->>'tip' is not null then[\s\S]*?select \* into v_tip_transfer from private\.stripe_tip_transfers/i);
  assert.match(finish, /stripe_tip_transfer_reference_mismatch/i);
  assert.match(finish, /stripe_tip_transfer_value_or_recipient_mismatch/i);
  assert.match(finish, /v_reversed not between coalesce\(v_tip_transfer\.amount_reversed_cents, 0\) and v_tip_transfer\.amount_cents/i);
  assert.match(migration, /add column if not exists amount_reversed_cents integer not null default 0/i);
  assert.match(migration, /'partially_reversed'/i);
  assert.match(webhookObservation, /hasTipReference/);
  assert.match(webhookObservation, /tip_transfer_reference_invalid/);
  assert.doesNotMatch(webhookObservation, /tip_transfer_reconciliation_required/);

});

test('guardian recipient mappings are immutable and every in-flight transfer keeps its original destination', () => {
  assert.match(migration, /unique \(authorization_id\)/i);
  assert.match(migration, /stripe_guardian_recipient_active_teen_environment/i);
  assert.match(migration, /stripe_guardian_recipient_active_guardian_environment/i);
  assert.doesNotMatch(migration, /unique \(teen_user_id, environment\)/i);
  assert.doesNotMatch(migration, /on conflict \(teen_user_id, environment\) do update/i);
  assert.match(migration, /guardian_recipient_mapping_id uuid/i);
  assert.match(migration, /guardian_recipient_mapping_id = coalesce\(guardian_recipient_mapping_id, v_mapping\.id\)/i);
  assert.match(migration, /where id = v_resolution\.guardian_recipient_mapping_id/i);
  assert.doesNotMatch(migration, /order by mapping\.created_at desc/i);
  assert.match(migration, /p_provider_transfer_id is null/i);
  assert.match(migration, /left\(p_provider_transfer_id, 3\) <> 'tr_'/i);
  assert.match(migration, /substr\(p_provider_transfer_id, 4\) ~ '\[\^A-Za-z0-9\]'/i);
  assert.match(migration, /p_provider_refund_id is null/i);
  assert.match(migration, /left\(p_provider_refund_id, 3\) <> 're_'/i);
  assert.match(migration, /substr\(p_provider_refund_id, 4\) ~ '\[\^A-Za-z0-9\]'/i);
  assert.match(migration, /p_provider_status is null or p_provider_status not in \('succeeded','processing','failed'\)/i);
  assert.match(migration, /insert into private\.stripe_job_transfers\([\s\S]*?payment_intent_id, connected_account_id, environment/i);
  assert.match(migration, /transfer\.connected_account_id <> account\.id[\s\S]*?recipient_changed_requires_financial_review/i);
  assert.match(migration, /mapping\.connected_account_id = transfer\.connected_account_id/i);
});
