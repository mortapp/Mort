import Stripe from "npm:stripe@23.2.0";
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { PublicError } from "../_shared/stripe.ts";
import {
  assertWebhookEventRoute,
  verifyWebhookEvent,
} from "../stripe-webhook/verification.ts";

const platformSecret = "whsec_platform";
const connectSecret = "whsec_connect";
const stripe = new Stripe("sk_test_placeholder", { telemetry: false });

function snapshot(verified: Awaited<ReturnType<typeof verifyWebhookEvent>>) {
  if (!("event" in verified)) throw new Error("Expected a snapshot event");
  return verified.event;
}

async function signature(body: string, secret: string, ageSeconds = 0) {
  const timestamp = Math.floor(Date.now() / 1000) - ageSeconds;
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const digest = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(`${timestamp}.${body}`),
  );
  const hex = Array.from(
    new Uint8Array(digest),
    (byte) => byte.toString(16).padStart(2, "0"),
  ).join("");
  return `t=${timestamp},v1=${hex}`;
}

async function signedEvent(account?: string, eventType?: string) {
  const event = {
    id: crypto.randomUUID(),
    object: "event",
    api_version: "2026-07-29.dahlia",
    created: Math.floor(Date.now() / 1000),
    data: { object: { id: "pi_test", object: "payment_intent" } },
    livemode: false,
    pending_webhooks: 1,
    request: null,
    type: eventType ??
      (account ? "account.updated" : "payment_intent.succeeded"),
    ...(account ? { account } : {}),
  };
  const body = JSON.stringify(event);
  return {
    body,
    signature: await signature(body, account ? connectSecret : platformSecret),
  };
}

async function signedV2AccountNotification(
  eventType = "v2.core.account[requirements].updated",
) {
  const notification = {
    id: `evt_${crypto.randomUUID().replaceAll("-", "")}`,
    type: eventType,
    created: new Date().toISOString(),
    livemode: false,
    related_object: {
      id: "acct_connected",
      type: "v2.core.account",
      url: "/v2/core/accounts/acct_connected",
    },
  };
  const body = JSON.stringify(notification);
  return { body, signature: await signature(body, connectSecret) };
}

Deno.test("accepts a valid platform signature", async () => {
  const signed = await signedEvent();
  const verified = await verifyWebhookEvent(
    stripe,
    signed.body,
    signed.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  assertEquals(verified.source, "platform");
  assertEquals(snapshot(verified).account, undefined);
});

Deno.test("accepts requires-action as a platform payment event", async () => {
  const signed = await signedEvent(undefined, "payment_intent.requires_action");
  const verified = await verifyWebhookEvent(
    stripe,
    signed.body,
    signed.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  assertEquals(verified.source, "platform");
  assertEquals(snapshot(verified).type, "payment_intent.requires_action");
  assertWebhookEventRoute(snapshot(verified), verified.source);
});

Deno.test("accepts a valid Connect signature", async () => {
  const signed = await signedEvent("acct_connected");
  const verified = await verifyWebhookEvent(
    stripe,
    signed.body,
    signed.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  assertEquals(verified.source, "connect");
  assertEquals(snapshot(verified).account, "acct_connected");
});

Deno.test("accepts a valid signed Accounts v2 Connect thin event", async () => {
  const signed = await signedV2AccountNotification();
  const verified = await verifyWebhookEvent(
    stripe,
    signed.body,
    signed.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  if (!("notification" in verified)) {
    throw new Error("Expected v2 notification");
  }
  assertEquals(verified.source, "connect");
  assertEquals(
    verified.notification.type,
    "v2.core.account[requirements].updated",
  );
  assertEquals(verified.notification.related_object.id, "acct_connected");
});

Deno.test("rejects signed Accounts v2 notifications outside the account Connect allowlist", async () => {
  const signed = await signedV2AccountNotification(
    "v2.core.account_person.updated",
  );
  await assertRejects(
    () =>
      verifyWebhookEvent(stripe, signed.body, signed.signature, {
        platform: platformSecret,
        connect: connectSecret,
      }),
    PublicError,
    "webhook_event_source_or_object_mismatch",
  );
});

Deno.test("routes account.deleted only as a correctly signed Connect event", async () => {
  const signed = await signedEvent("acct_connected", "account.deleted");
  const verified = await verifyWebhookEvent(
    stripe,
    signed.body,
    signed.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  assertEquals(verified.source, "connect");
  assertEquals(snapshot(verified).type, "account.deleted");
  assertWebhookEventRoute(snapshot(verified), verified.source);
});

Deno.test("rejects invalid signatures", async () => {
  const signed = await signedEvent();
  await assertRejects(
    () =>
      verifyWebhookEvent(stripe, signed.body, "t=1,v1=invalid", {
        platform: platformSecret,
        connect: connectSecret,
      }),
    PublicError,
  );
});

Deno.test("rejects a Connect event signed only with the platform secret", async () => {
  const signed = await signedEvent("acct_connected");
  const platformSigned = {
    ...signed,
    signature: await signature(signed.body, platformSecret),
  };
  await assertRejects(() =>
    verifyWebhookEvent(stripe, platformSigned.body, platformSigned.signature, {
      platform: platformSecret,
      connect: connectSecret,
    })
  );
});

Deno.test("rejects a platform event signed only with the Connect secret", async () => {
  const signed = await signedEvent();
  const connectSigned = {
    ...signed,
    signature: await signature(signed.body, connectSecret),
  };
  await assertRejects(() =>
    verifyWebhookEvent(stripe, connectSigned.body, connectSigned.signature, {
      platform: platformSecret,
      connect: connectSecret,
    })
  );
});

Deno.test("fails closed when the required secret is missing", async () => {
  const platform = await signedEvent();
  await assertRejects(() =>
    verifyWebhookEvent(stripe, platform.body, platform.signature, {
      platform: undefined,
      connect: connectSecret,
    })
  );

  const connect = await signedEvent("acct_connected");
  await assertRejects(() =>
    verifyWebhookEvent(stripe, connect.body, connect.signature, {
      platform: platformSecret,
      connect: undefined,
    })
  );
});

Deno.test("enforces platform and Connect event routing", async () => {
  const platform = await signedEvent();
  const verifiedPlatform = await verifyWebhookEvent(
    stripe,
    platform.body,
    platform.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  assertWebhookEventRoute(snapshot(verifiedPlatform), verifiedPlatform.source);

  const connect = await signedEvent("acct_connected");
  const verifiedConnect = await verifyWebhookEvent(
    stripe,
    connect.body,
    connect.signature,
    {
      platform: platformSecret,
      connect: connectSecret,
    },
  );
  assertWebhookEventRoute(snapshot(verifiedConnect), verifiedConnect.source);

  await assertRejects(async () => {
    assertWebhookEventRoute(snapshot(verifiedConnect), "platform");
  });
});

Deno.test("accepts dispute fund-movement and Connect deauthorization routes", async () => {
  const withdrawn = await signedEvent(undefined, "charge.dispute.funds_withdrawn");
  const verifiedWithdrawn = await verifyWebhookEvent(
    stripe,
    withdrawn.body,
    withdrawn.signature,
    { platform: platformSecret, connect: connectSecret },
  );
  assertWebhookEventRoute(snapshot(verifiedWithdrawn), verifiedWithdrawn.source);

  const deauth = await signedEvent("acct_connected", "account.application.deauthorized");
  const verifiedDeauth = await verifyWebhookEvent(
    stripe,
    deauth.body,
    deauth.signature,
    { platform: platformSecret, connect: connectSecret },
  );
  assertWebhookEventRoute(snapshot(verifiedDeauth), verifiedDeauth.source);
});

Deno.test("rejects a correctly signed but replayed (stale) platform payload", async () => {
  const signed = await signedEvent();
  const stale = await signature(signed.body, platformSecret, 60 * 60);
  await assertRejects(
    () =>
      verifyWebhookEvent(stripe, signed.body, stale, {
        platform: platformSecret,
        connect: connectSecret,
      }),
    PublicError,
    "invalid_webhook_signature_or_source",
  );
});

Deno.test("rejects a tampered body under a valid signature", async () => {
  const signed = await signedEvent();
  const tampered = signed.body.replace("pi_test", "pi_attacker");
  await assertRejects(
    () =>
      verifyWebhookEvent(stripe, tampered, signed.signature, {
        platform: platformSecret,
        connect: connectSecret,
      }),
    PublicError,
    "invalid_webhook_signature_or_source",
  );
});
