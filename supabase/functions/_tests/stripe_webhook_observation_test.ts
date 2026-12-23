import type Stripe from "npm:stripe@23.2.0";
import assert from "node:assert/strict";
import {
  observe,
  targetFor,
  targetForV2AccountNotification,
  webhookRoutes,
} from "../stripe-webhook/observation.ts";

const ids = {
  payment: "pi_test",
  dispute: "dp_test",
  transfer: "tr_test",
  refund: "re_test",
  charge: "ch_test",
  account: "acct_test",
  payout: "po_test",
} as const;
const metadata = {
  mort_environment: "test",
  mort_quote_ref: "quote",
  mort_contract_ref: "contract",
};
const defaults = {
  paymentIntents: {
    id: ids.payment,
    livemode: false,
    amount: 834,
    amount_received: 834,
    currency: "usd",
    metadata,
    status: "succeeded",
    latest_charge: ids.charge,
  },
  charges: { id: ids.charge, livemode: false, payment_intent: ids.payment },
  transfers: {
    id: ids.transfer,
    livemode: false,
    amount: 700,
    amount_reversed: 0,
    reversed: false,
    currency: "usd",
    metadata: { mort_environment: "test", mort_payment_ref: "payment" },
    destination: ids.account,
  },
  refunds: {
    id: ids.refund,
    charge: ids.charge,
    amount: 300,
    currency: "usd",
    status: "succeeded",
  },
  disputes: {
    id: ids.dispute,
    livemode: false,
    charge: ids.charge,
    amount: 834,
    currency: "usd",
    status: "needs_response",
    reason: "fraudulent",
    evidence_details: { due_by: 1795500000 },
  },
  accounts: {
    id: ids.account,
    type: "express",
    business_type: "individual",
    country: "US",
    default_currency: "usd",
    details_submitted: true,
    charges_enabled: false,
    payouts_enabled: true,
    capabilities: { transfers: "active" },
    requirements: {
      currently_due: [],
      past_due: [],
      pending_verification: [],
      eventually_due: [],
      disabled_reason: null,
    },
  },
  payouts: {
    id: ids.payout,
    livemode: false,
    amount: 700,
    currency: "usd",
    status: "paid",
  },
};

type Resource = keyof typeof defaults;
function provider(
  overrides: Partial<Record<Resource, Record<string, unknown>>> = {},
) {
  const calls: { name: string; args: unknown[] }[] = [];
  const values = Object.entries(defaults).map(([name, value]) => [
    name,
    {
      retrieve(...args: unknown[]) {
        calls.push({ name, args });
        return Promise.resolve({ ...value, ...overrides[name as Resource] });
      },
    },
  ]);
  return {
    stripe: Object.fromEntries(values) as Parameters<typeof observe>[0],
    calls,
  };
}

function event(type: string, id: string, account?: string): Stripe.Event {
  return { type, account, data: { object: { id } } } as Stripe.Event;
}

for (const source of ["platform", "connect"] as const) {
  for (const [type, kind] of Object.entries(webhookRoutes[source])) {
    Deno.test(`subscribed ${source}/${type} has a defined result`, async () => {
      const target = targetFor(
        event(
          type,
          type === "account.application.deauthorized" ? "ca_test" : ids[kind],
          source === "connect" ? ids.account : undefined,
        ),
        source,
      );
      assert.ok(target);
      const overrides = type === "transfer.canceled"
        ? { transfers: { amount_reversed: 700, reversed: true } }
        : {};
      const { stripe } = provider(overrides);
      const observed = await observe(stripe, target, "test", type);
      assert.equal(observed.kind, kind === "charge" ? "recorded" : kind);
    });
  }
}

Deno.test("delayed failure uses the current successful PaymentIntent, not the webhook snapshot", async () => {
  const { stripe } = provider();
  const target = targetFor(
    event("payment_intent.payment_failed", ids.payment),
    "platform",
  )!;
  const result = await observe(
    stripe,
    target,
    "test",
    "payment_intent.payment_failed",
  );
  assert.equal(result.state, "payment_intent.succeeded");
  assert.equal(result.amount, 834);
});

Deno.test("decline, processing and cancellation normalize without marking a payment successful", async () => {
  const target = targetFor(
    event("payment_intent.payment_failed", ids.payment),
    "platform",
  )!;
  for (
    const [providerState, expected] of [
      ["requires_payment_method", "payment_failed"],
      ["processing", "processing"],
      ["canceled", "canceled"],
    ]
  ) {
    const { stripe } = provider({
      paymentIntents: {
        status: providerState,
        amount_received: 0,
        last_payment_error: { code: "card_declined" },
      },
    });
    assert.equal(
      (await observe(stripe, target, "test", `payment_intent.${expected}`))
        .state,
      `payment_intent.${expected}`,
    );
  }
});

Deno.test("appeal dispute states normalize to active-review states", async () => {
  const target = targetFor(
    event("charge.dispute.updated", ids.dispute),
    "platform",
  )!;
  for (
    const [providerState, expected] of [
      ["appeal_needs_response", "needs_response"],
      ["appeal_under_review", "under_review"],
    ]
  ) {
    const { stripe } = provider({ disputes: { status: providerState } });
    assert.equal(
      (await observe(stripe, target, "test", "charge.dispute.updated")).state,
      expected,
    );
  }
});

Deno.test("rejects under-capture and cross-environment provider objects", async () => {
  const target = targetFor(
    event("payment_intent.succeeded", ids.payment),
    "platform",
  )!;
  await assert.rejects(
    () =>
      observe(
        provider({ paymentIntents: { amount_received: 800 } }).stripe,
        target,
        "test",
        "payment_intent.succeeded",
      ),
    /capture_amount_mismatch/,
  );
  await assert.rejects(
    () =>
      observe(
        provider({ paymentIntents: { livemode: true } }).stripe,
        target,
        "test",
        "payment_intent.succeeded",
      ),
    /identity_mismatch/,
  );
});

Deno.test("tracks partial transfer reversal even when Stripe's reversed flag is false", async () => {
  const target = targetFor(
    event("transfer.reversed", ids.transfer),
    "platform",
  )!;
  const { stripe } = provider({ transfers: { amount_reversed: 300 } });
  const observed = await observe(stripe, target, "test", "transfer.reversed");
  assert.equal(observed.state, "partially_reversed");
  assert.equal(observed.reversed, 300);
  assert.equal(observed.destination, ids.account);
  await assert.rejects(
    () => observe(stripe, target, "test", "transfer.canceled"),
    /requires_verified_reversal/,
  );
});

Deno.test("payout failure is read under the Connect account and keeps its safe reason", async () => {
  const { stripe, calls } = provider({
    payouts: { status: "failed", failure_code: "account_closed" },
  });
  const target = targetFor(
    event("payout.paid", ids.payout, ids.account),
    "connect",
  )!;
  const result = await observe(stripe, target, "test", "payout.paid");
  assert.equal(result.state, "failed");
  assert.equal(result.failure, "account_closed");
  assert.deepEqual(calls[0].args, [ids.payout, {}, {
    stripeAccount: ids.account,
  }]);
});

Deno.test("Express Connect status is read from guardian-owned account capabilities and requirements", async () => {
  const target = targetFor(
    event("account.updated", ids.account, ids.account),
    "connect",
  )!;
  const active = provider();
  const activeResult = await observe(
    active.stripe,
    target,
    "test",
    "account.updated",
  );
  assert.equal(activeResult.state, "complete");
  assert.equal(activeResult.payouts, true);
  assert.equal(activeResult.transfers, "active");
  assert.equal(activeResult.country, "US");
  assert.equal(activeResult.currency, "USD");
  assert.deepEqual(active.calls[0].args, [ids.account]);

  const pending = provider({
    accounts: {
      requirements: {
        currently_due: [],
        past_due: [],
        pending_verification: ["individual.verification.document"],
        eventually_due: [],
        disabled_reason: null,
      },
      capabilities: { transfers: "pending" },
      payouts_enabled: false,
    },
  });
  const restricted = provider({
    accounts: {
      requirements: {
        currently_due: [],
        past_due: ["individual.id_number"],
        pending_verification: [],
        eventually_due: [],
        disabled_reason: "requirements.past_due",
      },
      capabilities: { transfers: "inactive" },
      payouts_enabled: false,
    },
  });
  const pendingResult = await observe(
    pending.stripe,
    target,
    "test",
    "account.updated",
  );
  assert.equal(pendingResult.state, "in_progress");
  assert.equal(pendingResult.requirements, "pending_verification");
  assert.equal(pendingResult.guardian, "provider_managed_required");
  const restrictedResult = await observe(
    restricted.stripe,
    target,
    "test",
    "account.updated",
  );
  assert.equal(restrictedResult.state, "restricted");
  assert.equal(restrictedResult.requirements, "past_due");
  assert.equal(restrictedResult.disabled, "requirements.past_due");
});

Deno.test("Accounts v2 Connect notifications target and reconcile the recipient account", async () => {
  const notification = {
    type: "v2.core.account[configuration.recipient].capability_status_updated",
    related_object: {
      id: ids.account,
      type: "v2.core.account",
      url: `/v2/core/accounts/${ids.account}`,
    },
  } as Parameters<typeof targetForV2AccountNotification>[0];
  const target = targetForV2AccountNotification(notification);
  assert.ok(target);
  assert.deepEqual(target, {
    kind: "account",
    id: ids.account,
    account: ids.account,
    key: `account:${ids.account}:${ids.account}`,
  });

  const calls: unknown[][] = [];
  const stripe = {
    v2: {
      core: {
        accounts: {
          retrieve(...args: unknown[]) {
            calls.push(args);
            return Promise.resolve({
              id: ids.account,
              livemode: false,
              requirements: { entries: [] },
              configuration: {
                recipient: {
                  capabilities: {
                    stripe_balance: {
                      stripe_transfers: { status: "active" },
                      payouts: { status: "active" },
                    },
                  },
                },
              },
              identity: { country: "US" },
              defaults: { currency: "usd" },
            });
          },
        },
      },
    },
  } as unknown as Parameters<typeof observe>[0];
  const result = await observe(stripe, target, "test", notification.type);
  assert.equal(result.state, "complete");
  assert.equal(result.charges, false);
  assert.equal(result.payouts, true);
  assert.equal(result.transfers, "active");
  assert.equal(result.country, "US");
  assert.equal(result.currency, "USD");
  assert.deepEqual(calls, [[ids.account, {
    include: [
      "configuration.recipient",
      "defaults",
      "identity",
      "requirements",
    ],
  }]]);
});

Deno.test("Accounts v2 closed events make a guardian recipient permanently ineligible", async () => {
  const notification = {
    type: "v2.core.account.closed",
    related_object: {
      id: ids.account,
      type: "v2.core.account",
      url: `/v2/core/accounts/${ids.account}`,
    },
  } as Parameters<typeof targetForV2AccountNotification>[0];
  const target = targetForV2AccountNotification(notification);
  assert.ok(target);
  const result = await observe(
    {} as Parameters<typeof observe>[0],
    target,
    "test",
    notification.type,
  );
  assert.equal(result.state, "disconnected");
  assert.equal(result.disabled, "account_closed");
  assert.equal(result.transfers, "inactive");
});

Deno.test("deleted Connect accounts are routed and become permanently non-transferable", async () => {
  const target = targetFor(
    event("account.deleted", ids.account, ids.account),
    "connect",
  )!;
  assert.ok(target);
  const { stripe, calls } = provider({ accounts: { deleted: true } });
  const result = await observe(stripe, target, "test", "account.deleted");
  assert.equal(result.state, "disconnected");
  assert.equal(result.submitted, false);
  assert.equal(result.charges, false);
  assert.equal(result.payouts, false);
  assert.equal(result.transfers, "inactive");
  assert.equal(result.requirements, "restricted");
  assert.equal(result.guardian, "provider_managed_restricted");
  assert.equal(result.disabled, "account_deleted");
  assert.deepEqual(calls[0].args, [ids.account]);
});

Deno.test("tip dispute is normalized to a tip-scoped observation instead of retrying forever", async () => {
  const tipAttemptId = "550e8400-e29b-41d4-a716-446655440000";
  const { stripe } = provider({
    paymentIntents: {
      metadata: {
        mort_environment: "test",
        mort_tip_attempt_ref: tipAttemptId,
      },
    },
  });
  const target = targetFor(
    event("charge.dispute.created", ids.dispute),
    "platform",
  )!;
  const result = await observe(
    stripe,
    target,
    "test",
    "charge.dispute.created",
  );
  assert.equal(result.kind, "dispute");
  assert.equal(result.payment, ids.payment);
  assert.equal(result.tip, tipAttemptId);
  assert.equal(result.state, "needs_response");
  assert.equal(result.amount, 834);
  assert.equal(result.currency, "USD");
});

Deno.test("tip refund is normalized to a tip-scoped observation instead of retrying forever", async () => {
  const tipAttemptId = "550e8400-e29b-41d4-a716-446655440000";
  const { stripe } = provider({
    paymentIntents: {
      metadata: {
        mort_environment: "test",
        mort_tip_attempt_ref: tipAttemptId,
      },
    },
    refunds: { status: "pending" },
  });
  const target = targetFor(
    event("refund.created", ids.refund),
    "platform",
  )!;
  const result = await observe(stripe, target, "test", "refund.created");
  assert.equal(result.kind, "refund");
  assert.equal(result.payment, ids.payment);
  assert.equal(result.tip, tipAttemptId);
  assert.equal(result.state, "pending");
  assert.equal(result.amount, 300);
  assert.equal(result.currency, "USD");
});

Deno.test("malformed tip references in dispute and refund metadata fail closed", async () => {
  const { stripe } = provider({
    paymentIntents: {
      metadata: {
        mort_environment: "test",
        mort_tip_attempt_ref: "not-a-uuid",
      },
    },
  });
  const disputeTarget = targetFor(
    event("charge.dispute.created", ids.dispute),
    "platform",
  )!;
  const refundTarget = targetFor(
    event("refund.created", ids.refund),
    "platform",
  )!;
  await assert.rejects(
    () => observe(stripe, disputeTarget, "test", "charge.dispute.created"),
    /tip_dispute_reference_invalid/,
  );
  await assert.rejects(
    () => observe(stripe, refundTarget, "test", "refund.created"),
    /tip_refund_reference_invalid/,
  );
});

Deno.test("tip transfer observation preserves its tip reference and partial reversal", async () => {
  const tipAttemptId = "550e8400-e29b-41d4-a716-446655440000";
  const { stripe } = provider({
    transfers: {
      amount_reversed: 250,
      reversed: false,
      metadata: {
        mort_environment: "test",
        mort_tip_attempt_ref: tipAttemptId,
      },
    },
  });
  const target = targetFor(
    event("transfer.reversed", ids.transfer),
    "platform",
  )!;
  const result = await observe(stripe, target, "test", "transfer.reversed");
  assert.equal(result.kind, "transfer");
  assert.equal(result.tip, tipAttemptId);
  assert.equal(result.state, "partially_reversed");
  assert.equal(result.amount, 700);
  assert.equal(result.reversed, 250);
  assert.equal(result.currency, "USD");
  assert.equal(result.destination, ids.account);
});

Deno.test("invalid or ambiguous tip transfer metadata fails closed", async () => {
  const target = targetFor(
    event("transfer.created", ids.transfer),
    "platform",
  )!;
  await assert.rejects(
    () =>
      observe(
        provider({
          transfers: {
            metadata: {
              mort_environment: "test",
              mort_tip_attempt_ref: "not-a-uuid",
            },
          },
        }).stripe,
        target,
        "test",
        "transfer.created",
      ),
    /tip_transfer_reference_invalid/,
  );
  await assert.rejects(
    () =>
      observe(
        provider({
          transfers: {
            metadata: {
              mort_environment: "test",
              mort_tip_attempt_ref: "550e8400-e29b-41d4-a716-446655440000",
              mort_payment_ref: "payment",
            },
          },
        }).stripe,
        target,
        "test",
        "transfer.created",
      ),
    /transfer_ownership_metadata_ambiguous/,
  );
});

Deno.test("misrouted and malformed objects are rejected before a resource lookup", () => {
  assert.equal(targetFor(event("payout.failed", ids.payout), "platform"), null);
  assert.equal(
    targetFor(event("refund.failed", ids.refund, ids.account), "connect"),
    null,
  );
  assert.equal(
    targetFor(event("account.updated", "acct_other", ids.account), "connect"),
    null,
  );
  assert.equal(
    targetFor(event("payment_intent.succeeded", ids.transfer), "platform"),
    null,
  );
});
