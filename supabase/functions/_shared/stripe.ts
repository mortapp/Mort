import Stripe from "npm:stripe@23.2.0";
import { createClient, SupabaseClient, User } from "npm:@supabase/supabase-js@2.110.1";
import {
  constantTimeEqual,
  correlatedJson,
  safeErrorKind,
  structuredLog,
} from "./observability.ts";

export type StripeEnvironment = "test" | "live";

export type StripeRuntime = {
  mode: "sandbox" | "live";
  environment: StripeEnvironment;
  secretKey: string;
  publishableKey: string;
  webhookSecret?: string;
  connectWebhookSecret?: string;
  stripe: Stripe;
};

export type StripeContext = {
  user: User;
  accessToken: string;
  userClient: SupabaseClient;
  serviceClient: SupabaseClient;
};

const maximumBodyBytes = 32 * 1024;

// Pin one API version for every server Stripe client and for mobile ephemeral keys.
export const STRIPE_API_VERSION = "2026-11-18.endive" as const;

export function stripeSecretKeyMatchesEnvironment(
  secretKey: string,
  environment: StripeEnvironment,
) {
  if (environment === "test") {
    return secretKey.startsWith("sk_test_") || secretKey.startsWith("rk_test_");
  }
  return secretKey.startsWith("sk_live_") || secretKey.startsWith("rk_live_");
}

export function createStripeClient(secretKey: string) {
  return new Stripe(secretKey, {
    apiVersion: STRIPE_API_VERSION,
    maxNetworkRetries: 2,
    timeout: 20_000,
    telemetry: false,
  });
}

export const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info, x-mort-operations-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export function json(
  body: Record<string, unknown>,
  status = 200,
  traceId = crypto.randomUUID(),
) {
  return correlatedJson(body, status, traceId, corsHeaders);
}

export function options(request: Request) {
  return request.method === "OPTIONS" ? new Response("ok", { headers: corsHeaders }) : null;
}

export async function authenticate(request: Request): Promise<StripeContext> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) throw new PublicError("server_not_configured", 503);

  const authorization = request.headers.get("Authorization") ?? "";
  const match = authorization.match(/^Bearer\s+(.+)$/i);
  if (!match) throw new PublicError("authentication_required", 401);
  const accessToken = match[1];

  const authClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${accessToken}` } },
  });
  const { data, error } = await authClient.auth.getUser(accessToken);
  if (error || !data.user) throw new PublicError("invalid_session", 401);

  const serviceClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  return { user: data.user, accessToken, userClient: authClient, serviceClient };
}

export async function readJson<T extends Record<string, unknown>>(request: Request): Promise<T> {
  const declaredLength = Number(request.headers.get("content-length") ?? "0");
  if (Number.isFinite(declaredLength) && declaredLength > maximumBodyBytes) {
    throw new PublicError("payload_too_large", 413);
  }
  const text = await request.text();
  if (new TextEncoder().encode(text).byteLength > maximumBodyBytes) throw new PublicError("payload_too_large", 413);
  try {
    return (text.trim() ? JSON.parse(text) : {}) as T;
  } catch {
    throw new PublicError("invalid_json", 400);
  }
}

export async function requireRateLimit(context: StripeContext, action: string) {
  const { data, error } = await context.userClient.rpc("consume_my_edge_action_limit", {
    p_action: action,
  });
  if (error) throw new PublicError("rate_limit_check_failed", 503);
  if (data !== true) throw new PublicError("rate_limit_exceeded", 429);
}

export async function runtime(
  context: StripeContext,
  needsWebhookSecret = false,
  allowWhenPaymentsDisabled = false,
): Promise<StripeRuntime> {
  const mode = Deno.env.get("MORT_STRIPE_MODE") ?? "disabled";
  if (mode !== "sandbox" && mode !== "live") throw new PublicError("stripe_disabled", 503);
  const environment: StripeEnvironment = mode === "sandbox" ? "test" : "live";
  const secretKey = Deno.env.get(environment === "test" ? "STRIPE_TEST_SECRET_KEY" : "STRIPE_LIVE_SECRET_KEY");
  const publishableKey = Deno.env.get(environment === "test" ? "STRIPE_TEST_PUBLISHABLE_KEY" : "STRIPE_LIVE_PUBLISHABLE_KEY");
  const webhookSecret = Deno.env.get(environment === "test" ? "STRIPE_TEST_WEBHOOK_SECRET" : "STRIPE_LIVE_WEBHOOK_SECRET");
  if (!secretKey || !publishableKey || (needsWebhookSecret && !webhookSecret)) {
    throw new PublicError("stripe_server_not_configured", 503);
  }
  if (!stripeSecretKeyMatchesEnvironment(secretKey, environment)) throw new PublicError("stripe_key_mode_mismatch", 503);
  if (!publishableKey.startsWith(environment === "test" ? "pk_test_" : "pk_live_")) throw new PublicError("stripe_key_mode_mismatch", 503);
  if (needsWebhookSecret && !webhookSecret?.startsWith("whsec_")) throw new PublicError("stripe_webhook_not_configured", 503);

  const { data: featureStatus, error: featureError } = await context.serviceClient
    .rpc("get_runtime_feature_status");
  if (featureError || featureStatus?.ok !== true) {
    throw new PublicError("runtime_controls_unavailable", 503);
  }
  if (featureStatus.maintenance_mode === true) {
    throw new PublicError("maintenance_mode_active", 503);
  }
  if (featureStatus.payments_disabled === true && !allowWhenPaymentsDisabled) {
    throw new PublicError("payments_disabled", 503);
  }

  const { data, error } = await context.userClient.rpc("get_stripe_runtime_status");
  if (error || data?.environment !== environment || data?.mode !== mode) throw new PublicError("stripe_runtime_mode_mismatch", 503);
  if (mode === "live" && data?.live_mode_enabled !== true) throw new PublicError("stripe_live_disabled", 503);

  return {
    mode,
    environment,
    secretKey,
    publishableKey,
    webhookSecret,
    stripe: createStripeClient(secretKey),
  };
}

export function webhookRuntime(): StripeRuntime {
  const mode = Deno.env.get("MORT_STRIPE_MODE") ?? "disabled";
  if (mode !== "sandbox" && mode !== "live") throw new PublicError("stripe_disabled", 503);
  const environment: StripeEnvironment = mode === "sandbox" ? "test" : "live";
  const secretKey = Deno.env.get(environment === "test" ? "STRIPE_TEST_SECRET_KEY" : "STRIPE_LIVE_SECRET_KEY");
  const publishableKey = Deno.env.get(environment === "test" ? "STRIPE_TEST_PUBLISHABLE_KEY" : "STRIPE_LIVE_PUBLISHABLE_KEY");
  const webhookSecret = Deno.env.get(environment === "test" ? "STRIPE_TEST_WEBHOOK_SECRET" : "STRIPE_LIVE_WEBHOOK_SECRET");
  const connectWebhookSecret = Deno.env.get(environment === "test" ? "STRIPE_TEST_CONNECT_WEBHOOK_SECRET" : "STRIPE_LIVE_CONNECT_WEBHOOK_SECRET");
  if (!secretKey || !publishableKey || !webhookSecret) throw new PublicError("stripe_webhook_not_configured", 503);
  if (!stripeSecretKeyMatchesEnvironment(secretKey, environment) ||
      !publishableKey.startsWith(environment === "test" ? "pk_test_" : "pk_live_") ||
      !webhookSecret.startsWith("whsec_")) throw new PublicError("stripe_key_mode_mismatch", 503);
  if (connectWebhookSecret &&
    (!connectWebhookSecret.startsWith("whsec_") || constantTimeEqual(webhookSecret, connectWebhookSecret))) {
    throw new PublicError("stripe_connect_webhook_not_configured", 503);
  }
  return {
    mode,
    environment,
    secretKey,
    publishableKey,
    webhookSecret,
    connectWebhookSecret,
    stripe: createStripeClient(secretKey),
  };
}

export function serviceClient() {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) throw new PublicError("server_not_configured", 503);
  return createClient(supabaseUrl, serviceRoleKey, { auth: { persistSession: false, autoRefreshToken: false } });
}

export function requireOperationsSecret(request: Request) {
  const expected = Deno.env.get("MORT_STRIPE_OPERATIONS_SECRET");
  const supplied = request.headers.get("x-mort-operations-secret");
  if (!expected || !supplied || !constantTimeEqual(expected, supplied)) throw new PublicError("operations_authorization_required", 401);
}

export function validatedRedirectUrl(value: unknown, kind: "return" | "refresh") {
  if (typeof value !== "string" || value.length > 500) throw new PublicError(`invalid_${kind}_url`, 400);
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new PublicError(`invalid_${kind}_url`, 400);
  }
  const configured = (Deno.env.get("MORT_STRIPE_ALLOWED_REDIRECT_ORIGINS") ?? "https://mort-web.vercel.app")
    .split(",").map((origin) => origin.trim()).filter(Boolean);
  if (url.protocol !== "https:" || !configured.includes(url.origin)) throw new PublicError(`unapproved_${kind}_url`, 400);
  return url.toString();
}

export function providerStatus(status: string) {
  const allowed = new Set(["requires_payment_method", "requires_action", "processing", "succeeded", "canceled"]);
  return allowed.has(status) ? status : "requires_payment_method";
}

export function safeError(error: unknown, traceId = crypto.randomUUID()) {
  if (error instanceof PublicError) {
    structuredLog("warn", "stripe.request_rejected", traceId, {
      code: error.code,
      status: error.status,
    });
    return json({ ok: false, code: error.code }, error.status, traceId);
  }
  if (error instanceof Stripe.errors.StripeError) {
    const providerCode = safeProviderCode(error.code);
    structuredLog("error", "stripe.provider_failed", traceId, {
      kind: safeErrorKind(error),
      provider_code: providerCode,
    });
    return json({
      ok: false,
      code: "stripe_operation_failed",
      provider_code: providerCode,
    }, stripeProviderErrorHttpStatus(error.constructor.name, error.statusCode), traceId);
  }
  structuredLog("error", "stripe.function_failed", traceId, {
    kind: safeErrorKind(error),
  });
  return json({ ok: false, code: "stripe_operation_failed" }, 500, traceId);
}

export class PublicError extends Error {
  constructor(public readonly code: string, public readonly status: number) {
    super(code);
  }
}

export function assertUuid(value: unknown, field: string) {
  if (typeof value !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)) {
    throw new PublicError(`invalid_${field}`, 400);
  }
  return value;
}

export async function sha256(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest)).map((byte) => byte.toString(16).padStart(2, "0")).join("");
}


export function stripeProviderErrorHttpStatus(kind: string, providerStatus?: number) {
  const transientKinds = new Set([
    "StripeConnectionError",
    "StripeAPIError",
    "StripeRateLimitError",
    "StripeAuthenticationError",
    "StripePermissionError",
    "StripeIdempotencyError",
  ]);
  if (transientKinds.has(kind) || providerStatus === 429 ||
      (typeof providerStatus === "number" && providerStatus >= 500)) {
    return 503;
  }
  if (kind === "StripeCardError") return 402;
  if (typeof providerStatus === "number" && providerStatus >= 400 && providerStatus < 500) {
    return providerStatus;
  }
  // Unknown provider failures are retryable service failures, not client errors.
  return 503;
}

function safeProviderCode(code?: string) {
  return typeof code === "string" && /^[a-z0-9_]{2,80}$/.test(code) ? code : undefined;
}
