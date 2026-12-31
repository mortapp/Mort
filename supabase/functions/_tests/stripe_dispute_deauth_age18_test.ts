import type Stripe from "npm:stripe@23.2.0";
import { assertEquals } from "jsr:@std/assert@1";
import { observe, targetFor, webhookRoutes } from "../stripe-webhook/observation.ts";
import { assertWebhookEventRoute } from "../stripe-webhook/verification.ts";

Deno.test("dispute fund withdrawal and reinstatement are routed", () => {
  assertEquals(webhookRoutes.platform["charge.dispute.funds_withdrawn"], "dispute");
  assertEquals(webhookRoutes.platform["charge.dispute.funds_reinstated"], "dispute");
  assertWebhookEventRoute(
    { type: "charge.dispute.funds_withdrawn" } as Stripe.Event,
    "platform",
  );
  assertWebhookEventRoute(
    { type: "charge.dispute.funds_reinstated" } as Stripe.Event,
    "platform",
  );
});

Deno.test("funds_withdrawn observation uses the dispute object and recovered payment", async () => {
  const stripe = {
    disputes: {
      retrieve: () =>
        Promise.resolve({
          id: "dp_test",
          livemode: false,
          charge: "ch_test",
          payment_intent: "pi_test",
          amount: 834,
          currency: "usd",
          status: "needs_response",
          reason: "fraudulent",
          evidence_details: { due_by: 1795500000 },
        }),
    },
    paymentIntents: {
      retrieve: () =>
        Promise.resolve({
          id: "pi_test",
          livemode: false,
          metadata: {
            mort_environment: "test",
            mort_quote_ref: "quote",
            mort_contract_ref: "contract",
          },
        }),
    },
    charges: {
      retrieve: () => Promise.resolve({ id: "ch_test", livemode: false, payment_intent: "pi_test" }),
    },
  };
  const target = targetFor(
    { type: "charge.dispute.funds_withdrawn", data: { object: { id: "dp_test" } } } as Stripe.Event,
    "platform",
  )!;
  const observed = await observe(stripe as never, target, "test", "charge.dispute.funds_withdrawn");
  assertEquals(observed.state, "funds_withdrawn");
  assertEquals(observed.payment, "pi_test");
});

Deno.test("account.application.deauthorized disconnects the connected account", async () => {
  assertEquals(webhookRoutes.connect["account.application.deauthorized"], "account");
  const target = targetFor(
    {
      type: "account.application.deauthorized",
      account: "acct_test",
      data: { object: { id: "ca_test" } },
    } as Stripe.Event,
    "connect",
  )!;
  const observed = await observe({} as never, target, "test", "account.application.deauthorized");
  assertEquals(observed.state, "disconnected");
  assertEquals(observed.disabled, "application_deauthorized");
  assertEquals(observed.transfers, "inactive");
});
