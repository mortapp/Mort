import { assertEquals } from "jsr:@std/assert@1";
import { reconcileLedger } from "../_shared/stripe_reconciliation.ts";

const empty = {
  payments: [],
  transfers: [],
  reversals: [],
  refunds: [],
  disputes: [],
  payouts: [],
};

Deno.test("matched ledger produces an auditable matched result", () => {
  const result = reconcileLedger(
    {
      ...empty,
      payments: [{ provider_payment_intent_id: "pi_1", amount_cents: 834, status: "funded" }],
      transfers: [{
        provider_transfer_id: "tr_1",
        amount_cents: 700,
        amount_reversed_cents: 0,
        status: "paid",
      }],
    },
    {
      paymentIntents: [{ id: "pi_1", status: "succeeded", amount: 834 }],
      transfers: [{ id: "tr_1", amount: 700, amount_reversed: 0 }],
      reversals: [],
      refunds: [],
      disputes: [],
      payouts: [],
    },
    0,
  );
  assertEquals(result.matched, true);
  assertEquals(result.status, "matched");
  assertEquals(result.safe_result_code, "ledger_matched");
});

Deno.test("amount mismatch is recorded as a discrepancy", () => {
  const result = reconcileLedger(
    {
      ...empty,
      payments: [{ provider_payment_intent_id: "pi_1", amount_cents: 834 }],
    },
    {
      paymentIntents: [{ id: "pi_1", status: "succeeded", amount: 800 }],
      transfers: [],
      reversals: [],
      refunds: [],
      disputes: [],
      payouts: [],
    },
    0,
  );
  assertEquals(result.matched, false);
  assertEquals(result.status, "needs_review");
  assertEquals(result.findings[0].code, "payment_amount_mismatch");
});

Deno.test("stuck webhook leases fail reconciliation closed", () => {
  const result = reconcileLedger(empty, {
    paymentIntents: [],
    transfers: [],
    reversals: [],
    refunds: [],
    disputes: [],
    payouts: [],
  }, 2);
  assertEquals(result.matched, false);
  assertEquals(result.stuck_lease_count, 2);
  assertEquals(result.safe_result_code, "stuck_webhook_leases");
});
