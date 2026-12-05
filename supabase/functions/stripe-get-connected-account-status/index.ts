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

function requirementsStatus(account: {
  requirements?: {
    currently_due?: string[];
    past_due?: string[];
    pending_verification?: string[];
    eventually_due?: string[];
  } | null;
}) {
  const requirements = account.requirements;
  if ((requirements?.past_due?.length ?? 0) > 0) return "past_due";
  if ((requirements?.currently_due?.length ?? 0) > 0) return "currently_due";
  if ((requirements?.pending_verification?.length ?? 0) > 0) return "pending_verification";
  if ((requirements?.eventually_due?.length ?? 0) > 0) return "eventually_due";
  return "satisfied";
}

function capabilityStatus(value: string | undefined) {
  if (value === "active" || value === "pending" || value === "inactive") return value;
  if (value === "rejected" || value === "unrequested") return "restricted";
  return "inactive";
}

Deno.serve(async (request: Request) => {
  const preflight = options(request);
  if (preflight) return preflight;
  if (request.method !== "POST") return json({ ok: false, code: "post_required" }, 405);

  try {
    const context = await authenticate(request);
    await requireRateLimit(context, "stripe_guardian_connected_account_status");
    const payload = await readJson<{ teen_id?: unknown }>(request);
    const teenId = assertUuid(payload.teen_id, "teen_id");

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
    if (!prepared?.provider_account_id) return json({ ok: true, status: "not_started" });

    const account = await stripeRuntime.stripe.accounts.retrieve(prepared.provider_account_id);
    if (
      account.id !== prepared.provider_account_id ||
      account.livemode !== false ||
      account.type !== "express" ||
      account.business_type !== "individual"
    ) {
      throw new Error("stripe_guardian_account_response_mismatch");
    }

    const requirements = requirementsStatus(account);
    const transfers = capabilityStatus(account.capabilities?.transfers);
    const payoutsEnabled = account.payouts_enabled === true;
    const detailsSubmitted = account.details_submitted === true;
    const ready = detailsSubmitted && payoutsEnabled && transfers === "active" &&
      requirements === "satisfied";
    const onboardingStatus = ready
      ? "complete"
      : requirements === "past_due" || transfers === "restricted"
      ? "restricted"
      : requirements === "currently_due"
      ? "action_required"
      : "in_progress";

    const { error: recordError } = await context.serviceClient.rpc(
      "stripe_server_record_connected_account_status",
      {
        p_provider_account_id: account.id,
        p_environment: stripeRuntime.environment,
        p_onboarding_status: onboardingStatus,
        p_details_submitted: detailsSubmitted,
        p_charges_enabled: account.charges_enabled === true,
        p_payouts_enabled: payoutsEnabled,
        p_transfers_capability_status: transfers,
        p_requirements_status: requirements,
        p_guardian_requirement_status: ready
          ? "provider_managed_satisfied"
          : "provider_managed_required",
        p_disabled_reason_code: account.requirements?.disabled_reason ?? null,
        p_country: account.country?.toUpperCase() ?? null,
        p_default_currency: account.default_currency?.toUpperCase() ?? null,
      },
    );
    if (recordError) throw recordError;

    const { data: status, error: statusError } = await context.userClient.rpc(
      "get_my_stripe_payout_status",
    );
    if (statusError) throw statusError;
    return json({ ok: true, ...status, account_owner: "guardian" });
  } catch (error) {
    return safeError(error);
  }
});
