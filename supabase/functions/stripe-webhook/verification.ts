import Stripe from "npm:stripe@23.2.0";
import { PublicError } from "../_shared/stripe.ts";

export type WebhookSecrets = {
  platform: string | undefined;
  connect: string | undefined;
};

export type VerifiedWebhookEvent = {
  event: Stripe.Event;
  source: "platform" | "connect";
} | {
  notification: VerifiedConnectV2AccountNotification;
  source: "connect";
};

export type VerifiedConnectV2AccountNotification =
  & Stripe.V2.Core.EventNotification
  & {
    related_object: Stripe.V2.Core.Events.RelatedObject;
  };

export const connectV2AccountEventTypes = new Set([
  "v2.core.account.closed",
  "v2.core.account.created",
  "v2.core.account.updated",
  "v2.core.account[configuration.recipient].capability_status_updated",
  "v2.core.account[configuration.recipient].updated",
  "v2.core.account[defaults].updated",
  "v2.core.account[future_requirements].updated",
  "v2.core.account[identity].updated",
  "v2.core.account[requirements].updated",
]);

const platformEventTypes = new Set([
  "payment_intent.succeeded",
  "payment_intent.processing",
  "payment_intent.requires_action",
  "payment_intent.payment_failed",
  "payment_intent.canceled",
  "charge.dispute.created",
  "charge.dispute.updated",
  "charge.dispute.closed",
  "charge.dispute.funds_withdrawn",
  "charge.dispute.funds_reinstated",
  "transfer.created",
  "transfer.updated",
  "transfer.reversed",
  "refund.created",
  "refund.updated",
  "refund.failed",
  "charge.refunded",
]);

const connectEventTypes = new Set([
  "account.updated",
  "account.deleted",
  "account.application.deauthorized",
  "payout.created",
  "payout.updated",
  "payout.paid",
  "payout.failed",
  "payout.canceled",
]);

export async function verifyWebhookEvent(
  stripe: Stripe,
  rawBody: string,
  signature: string,
  secrets: WebhookSecrets,
): Promise<VerifiedWebhookEvent> {
  if (secrets.connect) {
    try {
      const notification = await stripe.parseEventNotificationAsync(
        rawBody,
        signature,
        secrets.connect,
      );
      if (!isConnectV2AccountNotification(notification)) {
        throw new PublicError("webhook_event_source_or_object_mismatch", 400);
      }
      return {
        notification: notification as VerifiedConnectV2AccountNotification,
        source: "connect",
      };
    } catch (error) {
      if (error instanceof PublicError) throw error;
      // Snapshot events are parsed by constructEventAsync below.
    }
  }

  let platformEvent: Stripe.Event | undefined;
  if (secrets.platform) {
    try {
      platformEvent = await stripe.webhooks.constructEventAsync(
        rawBody,
        signature,
        secrets.platform,
      );
    } catch {
      platformEvent = undefined;
    }
  }

  if (platformEvent && !platformEvent.account) {
    return { event: platformEvent, source: "platform" };
  }

  if (secrets.connect) {
    try {
      const connectEvent = await stripe.webhooks.constructEventAsync(
        rawBody,
        signature,
        secrets.connect,
      );
      if (connectEvent.account) {
        return { event: connectEvent, source: "connect" };
      }
    } catch {
      // Both signature paths are intentionally fail-closed below.
    }
  }

  throw new PublicError("invalid_webhook_signature_or_source", 401);
}

function isConnectV2AccountNotification(
  notification: Stripe.V2.Core.EventNotification,
): boolean {
  const candidate = notification as Stripe.V2.Core.EventNotification & {
    related_object?: Stripe.V2.Core.Events.RelatedObject | null;
  };
  const related = candidate.related_object;
  return connectV2AccountEventTypes.has(notification.type) &&
    related?.type === "v2.core.account" &&
    /^acct_[A-Za-z0-9]+$/.test(related.id);
}

export function assertWebhookEventRoute(
  event: Stripe.Event,
  source: VerifiedWebhookEvent["source"],
) {
  const allowed = source === "connect" ? connectEventTypes : platformEventTypes;
  if (!allowed.has(event.type)) {
    throw new PublicError("webhook_event_source_mismatch", 400);
  }
}
