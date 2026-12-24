import type Stripe from "npm:stripe@23.2.0";
import {
  json,
  options,
  requireOperationsSecret,
  safeError,
  serviceClient,
  webhookRuntime,
} from "../_shared/stripe.ts";
import {
  reconcileLedger,
  type LedgerSnapshot,
  type ProviderSnapshot,
} from "../_shared/stripe_reconciliation.ts";

Deno.serve(async (request: Request) => {
  const preflight = options(request);
  if (preflight) return preflight;
  if (request.method !== "POST") return json({ ok: false, code: "post_required" }, 405);
  try {
    requireOperationsSecret(request);
    const runtime = webhookRuntime();
    const supabase = serviceClient();
    const requestId = crypto.randomUUID();
    const { data: claimed, error: claimError } = await supabase.rpc(
      "stripe_server_claim_reconciliation_v1",
      {
        p_request_id: requestId,
        p_environment: runtime.environment,
        p_scope: "ledger",
        p_lease_seconds: 120,
      },
    );
    if (claimError) throw claimError;
    if (claimed?.claimed !== true) {
      return json({ ok: true, duplicate: true, status: claimed?.status ?? "started" });
    }

    const { data: ledger, error: ledgerError } = await supabase.rpc(
      "stripe_server_list_ledger_snapshot_v1",
      { p_environment: runtime.environment },
    );
    if (ledgerError) throw ledgerError;
    const { error: recoverError } = await supabase.rpc(
      "stripe_server_recover_stuck_webhook_leases_v1",
      { p_environment: runtime.environment },
    );
    if (recoverError) throw recoverError;
    const { data: leases, error: leaseError } = await supabase.rpc(
      "stripe_server_detect_stuck_webhook_leases_v1",
      { p_environment: runtime.environment },
    );
    if (leaseError) throw leaseError;

    const provider = await loadProviderSnapshot(runtime.stripe, ledger as LedgerSnapshot);
    const result = reconcileLedger(
      ledger as LedgerSnapshot,
      provider,
      Number(leases?.stuck_lease_count ?? 0),
    );
    const { data: completed, error: completeError } = await supabase.rpc(
      "stripe_server_complete_reconciliation_v1",
      {
        p_run_id: claimed.run_id,
        p_lease_token: claimed.lease_token,
        p_status: result.status,
        p_safe_result_code: result.safe_result_code,
        p_discrepancy_count: result.discrepancy_count,
        p_stuck_lease_count: result.stuck_lease_count,
      },
    );
    if (completeError) throw completeError;
    return json({
      ok: true,
      run_id: completed.run_id,
      status: completed.status,
      discrepancy_count: result.discrepancy_count,
      stuck_lease_count: result.stuck_lease_count,
    });
  } catch (error) {
    return safeError(error);
  }
});

async function loadProviderSnapshot(
  stripe: Stripe,
  ledger: LedgerSnapshot,
): Promise<ProviderSnapshot> {
  const paymentIntents = [];
  for (const payment of ledger.payments ?? []) {
    if (!payment.provider_payment_intent_id) continue;
    const item = await stripe.paymentIntents.retrieve(payment.provider_payment_intent_id);
    paymentIntents.push({ id: item.id, status: item.status, amount: item.amount });
  }
  const transfers = [];
  const reversals = [];
  for (const transfer of ledger.transfers ?? []) {
    if (!transfer.provider_transfer_id) continue;
    const item = await stripe.transfers.retrieve(transfer.provider_transfer_id);
    transfers.push({
      id: item.id,
      amount: item.amount,
      amount_reversed: item.amount_reversed,
    });
    for (const reversal of item.reversals?.data ?? []) {
      reversals.push({ id: reversal.id, amount: reversal.amount });
    }
  }
  const refunds = [];
  for (const refund of ledger.refunds ?? []) {
    if (!refund.provider_refund_id) continue;
    const item = await stripe.refunds.retrieve(refund.provider_refund_id);
    refunds.push({ id: item.id, status: item.status, amount: item.amount });
  }
  const disputes = [];
  for (const dispute of ledger.disputes ?? []) {
    if (!dispute.provider_dispute_id) continue;
    const item = await stripe.disputes.retrieve(dispute.provider_dispute_id);
    disputes.push({ id: item.id, status: item.status, amount: item.amount });
  }
  const payouts = [];
  for (const payout of ledger.payouts ?? []) {
    if (!payout.provider_payout_id) continue;
    payouts.push({
      id: payout.provider_payout_id,
      status: payout.status ?? "unknown",
      amount: payout.amount_cents ?? 0,
    });
  }
  return { paymentIntents, transfers, reversals, refunds, disputes, payouts };
}
