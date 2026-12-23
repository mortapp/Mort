import Stripe from "npm:stripe@23.2.0";
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import {
  classifyReversalFailure,
  createTransferReversal,
} from "../_shared/stripe_transfer_reversal.ts";

function stub(reply: Record<string, unknown> | Error) {
  const requests: { path: string; body: Record<string, unknown>; idempotency: string | null }[] = [];
  const stripe = new Stripe(["sk_test", "_synthetic_test_key"].join(""), {
    maxNetworkRetries: 0,
    httpClient: Stripe.createFetchHttpClient(async (input, options) => {
      const req = new Request(input, options);
      requests.push({
        path: new URL(req.url).pathname,
        body: Object.fromEntries(new URLSearchParams(await req.text())),
        idempotency: req.headers.get("Idempotency-Key"),
      });
      if (reply instanceof Error) throw reply;
      return Response.json(reply);
    }),
  });
  return { stripe, requests };
}

Deno.test("full transfer reversal is idempotent and amount-bound", async () => {
  const { stripe, requests } = stub({
    id: "trr_full",
    object: "transfer_reversal",
    amount: 700,
    transfer: "tr_job",
  });
  const result = await createTransferReversal(stripe, {
    reversal_record_id: "11111111-1111-4111-8111-111111111111",
    provider_transfer_id: "tr_job",
    amount_cents: 700,
    currency_code: "USD",
    status: "pending",
    idempotency_key: "test:transfer-reversal:full",
  }, "test");
  assertEquals(result.duplicate, false);
  assertEquals(result.reversal.id, "trr_full");
  assertEquals(requests[0].idempotency, "test:transfer-reversal:full");
  assertEquals(requests[0].body.amount, "700");
});

Deno.test("partial transfer reversal sends the requested amount", async () => {
  const { stripe, requests } = stub({
    id: "trr_partial",
    object: "transfer_reversal",
    amount: 250,
    transfer: "tr_job",
  });
  const result = await createTransferReversal(stripe, {
    reversal_record_id: "11111111-1111-4111-8111-111111111111",
    provider_transfer_id: "tr_job",
    amount_cents: 250,
    currency_code: "USD",
    status: "pending",
    idempotency_key: "test:transfer-reversal:partial",
  }, "test");
  assertEquals(result.reversal.amount, 250);
  assertEquals(requests[0].body.amount, "250");
});

Deno.test("existing recorded reversal does not call Stripe again", async () => {
  const { stripe, requests } = stub({ id: "trr_unused", amount: 1, transfer: "tr_job" });
  const result = await createTransferReversal(stripe, {
    existing: true,
    reversal_record_id: "11111111-1111-4111-8111-111111111111",
    provider_transfer_id: "tr_job",
    provider_reversal_id: "trr_existing",
    amount_cents: 700,
    currency_code: "USD",
    status: "succeeded",
    idempotency_key: "test:transfer-reversal:full",
  }, "test");
  assertEquals(result.duplicate, true);
  assertEquals(requests.length, 0);
});

Deno.test("insufficient connected-account balance is classified for ops review", () => {
  const classified = classifyReversalFailure({ code: "balance_insufficient" });
  assertEquals(classified.unrecovered, true);
  assertEquals(classified.failure_code, "balance_insufficient");
});

Deno.test("provider mismatch is rejected", async () => {
  const { stripe } = stub({
    id: "trr_full",
    object: "transfer_reversal",
    amount: 1,
    transfer: "tr_job",
  });
  await assertRejects(() =>
    createTransferReversal(stripe, {
      reversal_record_id: "11111111-1111-4111-8111-111111111111",
      provider_transfer_id: "tr_job",
      amount_cents: 700,
      currency_code: "USD",
      status: "pending",
      idempotency_key: "test:transfer-reversal:full",
    }, "test")
  );
});
