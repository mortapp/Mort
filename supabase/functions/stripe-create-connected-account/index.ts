import {
  assertUuid,
  authenticate,
  json,
  options,
  readJson,
  requireRateLimit,
  runtime,
  safeError,
} from "../_shared/stripe.ts";
import { createSandboxConnectAccount } from "../_shared/stripe_sandbox_connect.ts";

Deno.serve(async (request: Request) => {
  const preflight = options(request);
  if (preflight) return preflight;
  if (request.method !== "POST") {
    return json({ ok: false, code: "post_required" }, 405);
  }

  try {
    const context = await authenticate(request);
    await requireRateLimit(context, "stripe_connected_account_create");

    // Fail closed at the disabled/approval boundary before body validation so
    // an empty probe cannot skip the runtime gate with invalid_teen_id.
    const stripeRuntime = await runtime(context, false, true);
    const payload = await readJson<{ teen_id?: unknown }>(request);
    const teenId = assertUuid(payload.teen_id, "teen_id");

    // Connect onboarding is deliberately sandbox-only until the provider and
    // release approvals are complete. The authenticated caller must be the
    // legal guardian; the teen is only the MORT recipient mapping.
    if (
      stripeRuntime.mode !== "sandbox" || stripeRuntime.environment !== "test"
    ) {
      return json({ ok: false, code: "stripe_guardian_review_required" }, 403);
    }
    if (!context.user.email || !context.user.email_confirmed_at) {
      return json({ ok: false, code: "verified_guardian_email_required" }, 403);
    }

    const { data: prepared, error: prepareError } = await context.serviceClient
      .rpc(
        "stripe_server_prepare_guardian_connected_account",
        {
          p_guardian_user_id: context.user.id,
          p_teen_user_id: teenId,
          p_environment: stripeRuntime.environment,
        },
      );
    if (prepareError) throw prepareError;
    if (prepared?.ok !== true) {
      throw new Error("guardian_connected_account_preparation_failed");
    }

    let accountId = prepared.provider_account_id as string | null;
    if (
      prepared.existing === true && !/^acct_[A-Za-z0-9]+$/.test(accountId ?? "")
    ) {
      throw new Error("stripe_guardian_account_response_mismatch");
    }
    if (!accountId) {
      const account = await createSandboxConnectAccount(
        stripeRuntime,
        context.user.id,
        teenId,
      );
      accountId = account.id;
    }

    const { error: recordError } = await context.serviceClient.rpc(
      "stripe_server_record_guardian_connected_account",
      {
        p_guardian_user_id: context.user.id,
        p_teen_user_id: teenId,
        p_environment: stripeRuntime.environment,
        p_provider_account_id: accountId,
        p_country: "US",
        p_default_currency: "USD",
      },
    );
    if (recordError) throw recordError;

    return json({
      ok: true,
      created: prepared.existing !== true,
      status: "pending",
      account_owner: "guardian",
    });
  } catch (error) {
    return safeError(error);
  }
});
