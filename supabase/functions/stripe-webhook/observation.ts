import type Stripe from "npm:stripe@23.2.0";
import type { VerifiedConnectV2AccountNotification } from "./verification.ts";
import { connectV2AccountEventTypes } from "./verification.ts";

export const webhookRoutes = {
  platform: {
    "payment_intent.succeeded": "payment",
    "payment_intent.processing": "payment",
    "payment_intent.requires_action": "payment",
    "payment_intent.payment_failed": "payment",
    "payment_intent.canceled": "payment",
    "charge.dispute.created": "dispute",
    "charge.dispute.updated": "dispute",
    "charge.dispute.closed": "dispute",
    "charge.dispute.funds_withdrawn": "dispute",
    "charge.dispute.funds_reinstated": "dispute",
    "transfer.created": "transfer",
    "transfer.updated": "transfer",
    "transfer.reversed": "transfer",
    "transfer.canceled": "transfer",
    "refund.created": "refund",
    "refund.updated": "refund",
    "refund.failed": "refund",
    "charge.refunded": "charge",
  },
  connect: {
    "account.updated": "account",
    "account.deleted": "account",
    "account.application.deauthorized": "account",
    "payout.created": "payout",
    "payout.updated": "payout",
    "payout.paid": "payout",
    "payout.failed": "payout",
    "payout.canceled": "payout",
  },
} as const;

export type Source = keyof typeof webhookRoutes;
type Kind =
  | "payment"
  | "dispute"
  | "transfer"
  | "refund"
  | "charge"
  | "account"
  | "payout";
type Environment = "live" | "test";
type Observation = Record<string, string | number | null | boolean>;
type Provider = Pick<
  Stripe,
  | "paymentIntents"
  | "charges"
  | "disputes"
  | "transfers"
  | "refunds"
  | "payouts"
  | "accounts"
  | "v2"
>;

export function targetForV2AccountNotification(
  notification: VerifiedConnectV2AccountNotification,
) {
  const related = notification.related_object;
  if (
    !connectV2AccountEventTypes.has(notification.type) ||
    related.type !== "v2.core.account" ||
    !/^acct_[A-Za-z0-9]+$/.test(related.id)
  ) return null;
  return {
    kind: "account" as const,
    id: related.id,
    account: related.id,
    key: `account:${related.id}:${related.id}`,
  };
}

export function targetFor(event: Stripe.Event, source: Source) {
  const routes: Readonly<Record<string, Kind>> = webhookRoutes[source];
  const kind = Object.hasOwn(routes, event.type) ? routes[event.type] : null;
  if (
    source === "connect" &&
    (!event.account || !/^acct_[A-Za-z0-9]+$/.test(event.account))
  ) return null;
  if (source === "platform" && event.account) return null;
  if (kind === "account" && event.type === "account.application.deauthorized") {
    if (!event.account || !/^acct_[A-Za-z0-9]+$/.test(event.account)) return null;
    return {
      kind,
      id: event.account,
      account: event.account,
      key: `${kind}:${event.account}:${event.account}`,
    };
  }
  const id = ref(event.data?.object);
  const prefix = kind && ({
    payment: "pi",
    dispute: "dp",
    transfer: "tr",
    refund: "re",
    charge: "ch",
    account: "acct",
    payout: "po",
  } as const)[kind];
  if (
    !kind || !id || !prefix || !new RegExp(`^${prefix}_[A-Za-z0-9]+$`).test(id)
  ) return null;
  if (kind === "account" && id !== event.account) return null;
  return {
    kind,
    id,
    account: event.account ?? null,
    key: `${kind}:${event.account ?? "platform"}:${id}`,
  };
}

export async function observe(
  stripe: Provider,
  target: NonNullable<ReturnType<typeof targetFor>>,
  environment: Environment,
  eventType: string,
): Promise<Observation> {
  const { kind, id, account } = target;
  const base = { kind, id };
  switch (kind) {
    case "payment": {
      const item = await stripe.paymentIntents.retrieve(id);
      validate(item, id, environment);
      if (!ownsPayment(item, environment)) {
        return ignored("payment_intent_not_owned_by_mort");
      }
      const paymentStates: Record<string, string | null> = {
        succeeded: "succeeded",
        processing: "processing",
        requires_action: "requires_action",
        requires_payment_method: "payment_failed",
        canceled: "canceled",
        requires_confirmation: null,
        requires_capture: null,
      };
      const status = paymentStates[item.status];
      if (
        !status || (status === "payment_failed" && !item.last_payment_error)
      ) {
        return ignored("payment_intent_no_applicable_transition");
      }
      if (status === "succeeded" && item.amount_received !== item.amount) {
        throw new Error("payment_capture_amount_mismatch");
      }
      return {
        ...base,
        state: `payment_intent.${status}`,
        tip: item.metadata.mort_tip_attempt_ref || null,
        amount: item.amount,
        currency: item.currency.toUpperCase(),
        charge: ref(item.latest_charge),
        failure: item.last_payment_error?.code ?? null,
      };
    }
    case "transfer": {
      const item = await stripe.transfers.retrieve(id);
      validate(item, id, environment);
      const metadata = item.metadata ?? {};
      const hasTipReference = Object.hasOwn(metadata, "mort_tip_attempt_ref");
      const rawTip = metadata.mort_tip_attempt_ref;
      if (
        hasTipReference &&
        (typeof rawTip !== "string" ||
          !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
            .test(rawTip))
      ) {
        throw new Error("tip_transfer_reference_invalid");
      }
      const tip = hasTipReference ? rawTip as string : null;
      if (
        hasTipReference &&
        (metadata.mort_payment_ref || metadata.mort_resolution_ref)
      ) {
        throw new Error("transfer_ownership_metadata_ambiguous");
      }
      if (
        !hasTipReference && !metadata.mort_payment_ref &&
        !metadata.mort_resolution_ref
      ) {
        return ignored("transfer_not_owned_by_mort");
      }
      if (metadata.mort_environment !== environment) {
        throw new Error("transfer_environment_metadata_mismatch");
      }
      const reversed = item.amount_reversed;
      if (
        !Number.isSafeInteger(reversed) || reversed < 0 ||
        reversed > item.amount ||
        item.reversed !== (reversed === item.amount)
      ) throw new Error("inconsistent_transfer_reversal");
      if (eventType === "transfer.canceled" && !item.reversed) {
        throw new Error("transfer_cancellation_requires_verified_reversal");
      }
      return {
        ...base,
        ...(hasTipReference ? { tip } : {}),
        amount: item.amount,
        currency: item.currency.toUpperCase(),
        destination: ref(item.destination),
        reversed,
        state: item.reversed
          ? "reversed"
          : reversed > 0
          ? "partially_reversed"
          : "paid",
      };
    }
    case "payout": {
      if (!account) throw new Error("payout_account_required");
      const item = await stripe.payouts.retrieve(id, {}, {
        stripeAccount: account,
      });
      validate(item, id, environment);
      if (
        !["pending", "in_transit", "paid", "failed", "canceled"].includes(
          item.status,
        )
      ) {
        throw new Error("unknown_payout_status");
      }
      return {
        ...base,
        account,
        state: item.status,
        amount: item.amount,
        currency: item.currency.toUpperCase(),
        arrival: timestamp(item.arrival_date),
        failure: item.failure_code ?? null,
      };
    }
    case "refund": {
      const item = await stripe.refunds.retrieve(id);
      // Refund objects have no livemode field. Their owning PaymentIntent supplies that check.
      if (item.id !== id) throw new Error("provider_object_identity_mismatch");
      const payment = await relatedPayment(
        stripe,
        ref(item.payment_intent),
        ref(item.charge),
        environment,
      );
      if (!payment) return ignored("refund_not_owned_by_mort");
      const state = item.status === "requires_action" ? "pending" : item.status;
      if (
        !state ||
        !["pending", "succeeded", "failed", "canceled"].includes(state)
      ) {
        throw new Error("unknown_refund_status");
      }
      const tip = payment.metadata.mort_tip_attempt_ref;
      if (tip) {
        if (
          !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
            .test(tip)
        ) {
          throw new Error("tip_refund_reference_invalid");
        }
        return {
          ...base,
          payment: payment.id,
          tip,
          state,
          amount: item.amount,
          currency: item.currency.toUpperCase(),
          failure: item.failure_reason ?? null,
        };
      }
      return {
        ...base,
        payment: payment.id,
        state,
        amount: item.amount,
        currency: item.currency.toUpperCase(),
        failure: item.failure_reason ?? null,
      };
    }
    case "charge":
      // This summary has no stable list of refund objects. Dedicated refund events are authoritative.
      return {
        kind: "recorded",
        code: "charge_refund_summary_dedicated_events_authoritative",
      };
    case "dispute": {
      const item = await stripe.disputes.retrieve(id);
      validate(item, id, environment);
      const payment = await relatedPayment(
        stripe,
        ref(item.payment_intent),
        ref(item.charge),
        environment,
      );
      if (!payment) return ignored("dispute_not_owned_by_mort");
      const disputeStates: Record<string, string> = {
        warning_needs_response: "warning_received",
        warning_under_review: "under_review",
        warning_closed: "closed",
        needs_response: "needs_response",
        under_review: "under_review",
        appeal_needs_response: "needs_response",
        appeal_under_review: "under_review",
        won: "won",
        lost: "lost",
        prevented: "closed",
      };
      const state = eventType === "charge.dispute.funds_withdrawn"
        ? "funds_withdrawn"
        : eventType === "charge.dispute.funds_reinstated"
        ? "funds_reinstated"
        : disputeStates[item.status];
      if (!state) throw new Error("unknown_dispute_status");
      const tip = payment.metadata.mort_tip_attempt_ref;
      if (tip) {
        if (
          !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
            .test(tip)
        ) {
          throw new Error("tip_dispute_reference_invalid");
        }
        return {
          ...base,
          payment: payment.id,
          tip,
          state,
          amount: item.amount,
          currency: item.currency.toUpperCase(),
          reason: item.reason,
          evidenceDue: timestamp(item.evidence_details?.due_by),
        };
      }
      return {
        ...base,
        payment: payment.id,
        state,
        amount: item.amount,
        currency: item.currency.toUpperCase(),
        reason: item.reason,
        evidenceDue: timestamp(item.evidence_details?.due_by),
      };
    }
    case "account": {
      if (
        eventType.startsWith("v2.core.account.") ||
        eventType.startsWith("v2.core.account[")
      ) {
        if (eventType === "v2.core.account.closed") {
          return {
            ...base,
            state: "disconnected",
            submitted: false,
            charges: false,
            payouts: false,
            transfers: "inactive",
            requirements: "restricted",
            guardian: "provider_managed_restricted",
            disabled: "account_closed",
            country: null,
            currency: null,
          };
        }
        const account = await stripe.v2.core.accounts.retrieve(id, {
          include: [
            "configuration.recipient",
            "defaults",
            "identity",
            "requirements",
          ],
        });
        if (
          account.id !== id || account.livemode !== (environment === "live")
        ) {
          throw new Error("stripe_account_reference_mismatch");
        }
        const requirementStatuses = (account.requirements?.entries ?? []).map((
          entry,
        ) => entry.minimum_deadline.status);
        const requirements = requirementStatuses.includes("past_due")
          ? "past_due"
          : requirementStatuses.includes("currently_due")
          ? "currently_due"
          : requirementStatuses.includes("eventually_due")
          ? "eventually_due"
          : "satisfied";
        const capabilities = account.configuration?.recipient?.capabilities
          ?.stripe_balance;
        const transfers = capabilityStatus(
          capabilities?.stripe_transfers?.status,
        );
        const payouts = capabilityStatus(capabilities?.payouts?.status);
        const payoutsEnabled = payouts === "active";
        const detailsSubmitted = !["currently_due", "past_due"].includes(
          requirements,
        );
        const ready = detailsSubmitted && payoutsEnabled &&
          transfers === "active" &&
          requirements === "satisfied";
        return {
          ...base,
          state: ready
            ? "complete"
            : requirements === "past_due" || transfers === "restricted" ||
                payouts === "restricted"
            ? "restricted"
            : requirements === "currently_due"
            ? "action_required"
            : "in_progress",
          submitted: detailsSubmitted,
          charges: false,
          payouts: payoutsEnabled,
          transfers,
          requirements,
          guardian: ready
            ? "provider_managed_satisfied"
            : "provider_managed_required",
          disabled: requirements === "past_due"
            ? "requirements_past_due"
            : transfers === "restricted" || payouts === "restricted"
            ? "recipient_capability_restricted"
            : null,
          country: account.identity?.country?.toUpperCase() ?? null,
          currency: account.defaults?.currency?.toUpperCase() ?? null,
        };
      }
      if (eventType === "account.application.deauthorized") {
        return {
          ...base,
          state: "disconnected",
          submitted: false,
          charges: false,
          payouts: false,
          transfers: "inactive",
          requirements: "restricted",
          guardian: "provider_managed_restricted",
          disabled: "application_deauthorized",
          country: null,
          currency: null,
        };
      }
      const item = await stripe.accounts.retrieve(id);
      if (item.id !== id) throw new Error("stripe_account_reference_mismatch");
      // A deleted Connect account must revoke recipient readiness. It is
      // normalized to the existing disconnected/restricted states supported
      // by the database contract, so no new database enum or live migration
      // is needed to fail closed.
      if (isDeleted(item)) {
        return {
          ...base,
          state: "disconnected",
          submitted: false,
          charges: false,
          payouts: false,
          transfers: "inactive",
          requirements: "restricted",
          guardian: "provider_managed_restricted",
          disabled: "account_deleted",
          country: null,
          currency: null,
        };
      }
      const currentlyDue = item.requirements?.currently_due ?? [];
      const pastDue = item.requirements?.past_due ?? [];
      const pendingVerification = item.requirements?.pending_verification ?? [];
      const eventuallyDue = item.requirements?.eventually_due ?? [];
      const requirements = pastDue.length > 0
        ? "past_due"
        : currentlyDue.length > 0
        ? "currently_due"
        : pendingVerification.length > 0
        ? "pending_verification"
        : eventuallyDue.length > 0
        ? "eventually_due"
        : "satisfied";
      const rawTransfers = item.capabilities?.transfers ?? "inactive";
      const transfers = ["active", "pending", "inactive"].includes(rawTransfers)
        ? rawTransfers
        : "restricted";
      const payouts = item.payouts_enabled === true;
      const ready = item.details_submitted === true && payouts &&
        transfers === "active" && requirements === "satisfied";
      return {
        ...base,
        state: ready
          ? "complete"
          : requirements === "past_due" || transfers === "restricted"
          ? "restricted"
          : requirements === "currently_due"
          ? "action_required"
          : "in_progress",
        submitted: item.details_submitted === true,
        charges: item.charges_enabled === true,
        payouts,
        transfers,
        requirements,
        guardian: ready
          ? "provider_managed_satisfied"
          : "provider_managed_required",
        disabled: item.requirements?.disabled_reason ?? null,
        country: item.country?.toUpperCase() ?? null,
        currency: item.default_currency?.toUpperCase() ?? null,
      };
    }
  }
}

function ref(value: unknown): string | null {
  if (typeof value === "string") return value;
  if (
    value && typeof value === "object" && "id" in value &&
    typeof value.id === "string"
  ) return value.id;
  return null;
}

function timestamp(value?: number | null) {
  return value ? new Date(value * 1000).toISOString() : null;
}

function ignored(code: string): Observation {
  return { kind: "ignored", code };
}

function capabilityStatus(value: string | undefined) {
  if (value === "active" || value === "pending" || value === "inactive") {
    return value;
  }
  if (
    value === "rejected" || value === "unrequested" || value === "restricted"
  ) return "restricted";
  return "inactive";
}

function validate(
  item: { id: string; livemode: boolean },
  id: string,
  environment: Environment,
) {
  if (item.id !== id || item.livemode !== (environment === "live")) {
    throw new Error("provider_object_identity_mismatch");
  }
}

function isDeleted(item: object) {
  return "deleted" in item && item.deleted === true;
}

function ownsPayment(item: Stripe.PaymentIntent, environment: Environment) {
  const metadata = item.metadata ?? {};
  return metadata.mort_environment === environment &&
    (!!metadata.mort_tip_attempt_ref ||
      (!!metadata.mort_quote_ref && !!metadata.mort_contract_ref));
}

async function relatedPayment(
  stripe: Provider,
  intentId: string | null,
  chargeId: string | null,
  environment: Environment,
) {
  if (!intentId && chargeId) {
    const charge = await stripe.charges.retrieve(chargeId);
    validate(charge, chargeId, environment);
    intentId = ref(charge.payment_intent);
  }
  if (!intentId) return null;
  const payment = await stripe.paymentIntents.retrieve(intentId);
  validate(payment, intentId, environment);
  return ownsPayment(payment, environment) ? payment : null;
}
