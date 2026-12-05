import {
  assertUuid,
  authenticate,
  json,
  options,
  readJson,
  requireRateLimit,
  runtime,
  safeError,
  validatedRedirectUrl,
} from "../_shared/stripe.ts";

Deno.serve(async (request: Request) => {
  const preflight = options(request);
  if (preflight) return preflight;
  if (request.method !== "POST") return json({ ok: false, code: "post_required" }, 405);

  try {
    const context = await authenticate(request);
    await requireRateLimit(context, "stripe_guardian_onboarding_link");
    const payload = await readJson<{
      teen_id?: unknown;
      return_url?: unknown;
      refresh_url?: unknown;
    }>(request);
    const teenId = assertUuid(payload.teen_id, "teen_id");
    const returnUrl = validatedRedirectUrl(payload.return_url, "return");
    const refreshUrl = validatedRedirectUrl(payload.refresh_url, "refresh");

    const stripeRuntime = await runtime(context, false, true);
    if (stripeRuntime.mode !== "sandbox" || stripeRuntime.environment !== "test") {
      return json({ ok: false, code: "stripe_guardian_review_required" }, 403);
    }

    const { data: prepared, error: prepareError } = await context.serviceClient.rpc(
      "stripe_server_prepare_guardian_connected_account",
      {
        p_guardian_user_id: context.user.id,
        p_teen_user_id: teenId,
        p_environment: stripeRuntime.environment,
      },
    );
    if (prepareError) throw prepareError;
    if (
      prepared?.ok !== true ||
      typeof prepared.provider_account_id !== "string" ||
      !/^acct_[A-Za-z0-9]+$/.test(prepared.provider_account_id)
    ) {
      throw new Error("guardian_connected_account_required");
    }

    const link = await stripeRuntime.stripe.accountLinks.create({
      account: prepared.provider_account_id,
      refresh_url: refreshUrl,
      return_url: returnUrl,
      type: "account_onboarding",
    });
    const expires = link.expires_at * 1000;
    let linkUrl: URL | undefined;
    try {
      linkUrl = new URL(link.url);
    } catch {
      // Invalid provider URLs are rejected below.
    }
    if (
      !Number.isFinite(expires) || expires <= Date.now() ||
      linkUrl?.origin !== "https://connect.stripe.com" ||
      linkUrl.username || linkUrl.password
    ) {
      throw new Error("stripe_guardian_onboarding_link_response_mismatch");
    }

    const { error: recordError } = await context.serviceClient.rpc(
      "stripe_server_record_onboarding_session",
      {
        p_user_id: context.user.id,
        p_environment: stripeRuntime.environment,
        p_provider_account_link_id: null,
        p_return_url_origin: new URL(returnUrl).origin,
        p_refresh_url_origin: new URL(refreshUrl).origin,
        p_expires_at: new Date(expires).toISOString(),
      },
    );
    if (recordError) throw recordError;

    return json({
      ok: true,
      onboarding_url: link.url,
      expires_at: new Date(expires).toISOString(),
      account_owner: "guardian",
    });
  } catch (error) {
    return safeError(error);
  }
});
