import {
  assertUuid,
  authenticate,
  json,
  options,
  readJson,
  requireOperationsSecret,
  runtime,
  safeError,
} from "../_shared/stripe.ts";
import {
  classifyReversalFailure,
  createTransferReversal,
  type PreparedReversal,
} from "../_shared/stripe_transfer_reversal.ts";

Deno.serve(async (request: Request) => {
  const preflight = options(request);
  if (preflight) return preflight;
  if (request.method !== "POST") return json({ ok: false, code: "post_required" }, 405);
  try {
    requireOperationsSecret(request);
    const context = await authenticate(request);
    const payload = await readJson<{
      provider_transfer_id?: unknown;
      amount_cents?: unknown;
      reason_code?: unknown;
    }>(request);
    const transferId = typeof payload.provider_transfer_id === "string"
      ? payload.provider_transfer_id
      : "";
    const amount = Number(payload.amount_cents);
    const reason = typeof payload.reason_code === "string" ? payload.reason_code : "";
    const stripeRuntime = await runtime(context);
    const { data: prepared, error } = await context.serviceClient.rpc(
      "stripe_server_prepare_transfer_reversal_v1",
      {
        p_environment: stripeRuntime.environment,
        p_provider_transfer_id: transferId,
        p_amount_cents: amount,
        p_reason_code: reason,
        p_requested_by: context.user.id,
      },
    );
    if (error) throw error;
    try {
      const created = await createTransferReversal(
        stripeRuntime.stripe,
        prepared as PreparedReversal,
        stripeRuntime.environment,
      );
      const { data: recorded, error: recordError } = await context.serviceClient.rpc(
        "stripe_server_record_transfer_reversal_v1",
        {
          p_reversal_record_id: prepared.reversal_record_id,
          p_provider_reversal_id: created.reversal.id,
          p_status: "succeeded",
          p_unrecovered_cents: 0,
        },
      );
      if (recordError) throw recordError;
      return json({
        ok: true,
        duplicate: created.duplicate,
        reversal_record_id: recorded.reversal_record_id,
        status: recorded.status,
      });
    } catch (providerError) {
      const classified = classifyReversalFailure(providerError);
      await context.serviceClient.rpc("stripe_server_record_transfer_reversal_v1", {
        p_reversal_record_id: prepared.reversal_record_id,
        p_provider_reversal_id: null,
        p_status: classified.unrecovered ? "needs_review" : "failed",
        p_unrecovered_cents: classified.unrecovered ? amount : 0,
        p_failure_code: classified.failure_code,
      });
      if (classified.unrecovered) {
        return json({
          ok: false,
          code: "negative_balance_review_required",
          reversal_record_id: prepared.reversal_record_id,
        }, 409);
      }
      throw providerError;
    }
  } catch (error) {
    return safeError(error);
  }
});
