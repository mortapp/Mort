export type LedgerSnapshot = {
  payments: Array<{ provider_payment_intent_id?: string | null; status?: string; amount_cents?: number }>;
  transfers: Array<{ provider_transfer_id?: string | null; status?: string; amount_cents?: number; amount_reversed_cents?: number }>;
  reversals: Array<{ provider_reversal_id?: string | null; status?: string; amount_cents?: number }>;
  refunds: Array<{ provider_refund_id?: string | null; status?: string; amount_cents?: number }>;
  disputes: Array<{ provider_dispute_id?: string | null; status?: string; amount_cents?: number }>;
  payouts: Array<{ provider_payout_id?: string | null; status?: string; amount_cents?: number }>;
};

export type ProviderSnapshot = {
  paymentIntents: Array<{ id: string; status: string; amount: number }>;
  transfers: Array<{ id: string; amount: number; amount_reversed: number }>;
  reversals: Array<{ id: string; amount: number }>;
  refunds: Array<{ id: string; status: string | null; amount: number }>;
  disputes: Array<{ id: string; status: string; amount: number }>;
  payouts: Array<{ id: string; status: string; amount: number }>;
};

export type ReconciliationFinding = {
  kind: string;
  provider_id: string;
  code: string;
};

export function reconcileLedger(
  ledger: LedgerSnapshot,
  provider: ProviderSnapshot,
  stuckLeaseCount: number,
) {
  const findings: ReconciliationFinding[] = [];

  for (const payment of ledger.payments ?? []) {
    if (!payment.provider_payment_intent_id) continue;
    const remote = provider.paymentIntents.find((item) => item.id === payment.provider_payment_intent_id);
    if (!remote) {
      findings.push({
        kind: "payment",
        provider_id: payment.provider_payment_intent_id,
        code: "ledger_payment_missing_at_provider",
      });
      continue;
    }
    if (remote.amount !== payment.amount_cents) {
      findings.push({
        kind: "payment",
        provider_id: remote.id,
        code: "payment_amount_mismatch",
      });
    }
  }

  for (const transfer of ledger.transfers ?? []) {
    if (!transfer.provider_transfer_id) continue;
    const remote = provider.transfers.find((item) => item.id === transfer.provider_transfer_id);
    if (!remote) {
      findings.push({
        kind: "transfer",
        provider_id: transfer.provider_transfer_id,
        code: "ledger_transfer_missing_at_provider",
      });
      continue;
    }
    if (
      remote.amount !== transfer.amount_cents ||
      remote.amount_reversed !== (transfer.amount_reversed_cents ?? 0)
    ) {
      findings.push({
        kind: "transfer",
        provider_id: remote.id,
        code: "transfer_amount_or_reversal_mismatch",
      });
    }
  }

  for (const reversal of ledger.reversals ?? []) {
    if (!reversal.provider_reversal_id) continue;
    const remote = provider.reversals.find((item) => item.id === reversal.provider_reversal_id);
    if (!remote || remote.amount !== reversal.amount_cents) {
      findings.push({
        kind: "reversal",
        provider_id: reversal.provider_reversal_id,
        code: "reversal_mismatch",
      });
    }
  }

  for (const refund of ledger.refunds ?? []) {
    if (!refund.provider_refund_id) continue;
    const remote = provider.refunds.find((item) => item.id === refund.provider_refund_id);
    if (!remote || remote.amount !== refund.amount_cents) {
      findings.push({
        kind: "refund",
        provider_id: refund.provider_refund_id,
        code: "refund_mismatch",
      });
    }
  }

  for (const dispute of ledger.disputes ?? []) {
    if (!dispute.provider_dispute_id) continue;
    const remote = provider.disputes.find((item) => item.id === dispute.provider_dispute_id);
    if (!remote || remote.amount !== dispute.amount_cents) {
      findings.push({
        kind: "dispute",
        provider_id: dispute.provider_dispute_id,
        code: "dispute_mismatch",
      });
    }
  }

  for (const payout of ledger.payouts ?? []) {
    if (!payout.provider_payout_id) continue;
    const remote = provider.payouts.find((item) => item.id === payout.provider_payout_id);
    if (!remote || remote.amount !== payout.amount_cents) {
      findings.push({
        kind: "payout",
        provider_id: payout.provider_payout_id,
        code: "payout_mismatch",
      });
    }
  }

  if (stuckLeaseCount > 0) {
    findings.push({
      kind: "webhook",
      provider_id: "stuck_leases",
      code: "stuck_webhook_leases",
    });
  }

  return {
    matched: findings.length === 0,
    discrepancy_count: findings.length,
    stuck_lease_count: stuckLeaseCount,
    findings,
    status: findings.length === 0 ? "matched" as const : "needs_review" as const,
    safe_result_code: findings.length === 0
      ? "ledger_matched"
      : stuckLeaseCount > 0 && findings.length === 1
      ? "stuck_webhook_leases"
      : "ledger_discrepancy_detected",
  };
}
