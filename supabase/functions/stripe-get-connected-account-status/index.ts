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

type V2Requirement = { minimum_deadline?: { status?: string } };
type V2RecipientAccount = {
  id: string;
  livemode: boolean;
  identity?: { country?: string };
  defaults?: { currency?: string };
  configuration?: {
    recipient?: {
      capabilities?: {
        stripe_balance?: {
          stripe_transfers?: { status?: string };
          payouts?: { status?: string };
        };
      };
    };
  };
  requirements?: { entries?: V2Requirement[] };
};

function requirementsStatus(entries: V2Requirement[]) {
  const statuses = entries.map((entry) => entry.minimum_deadline?.status);
  if (statuses.includes("past_due")) return "past_due";
  if (statuses.includes("currently_due")) return "currently_due";
  if (statuses.includes("pending_verification")) return "pending_verification";
  if (statuses.includes("eventually_due")) return "eventually_due";
  return "satisfied";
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

Deno.serve(async (request: Request) => {
  const preflight = options(request);
  if (preflight) return preflight;
  if (request.method !== "POST") {
    return json({ ok: false, code: "post_required" }, 405);
  }

  try {
    const context = await authenticate(request);
    await requireRateLimit(context, "stripe_connected_account_status");
    const payload = await readJson<{ teen_id?: unknown }>(request);

    const stripeRuntime = await runtime(context, false, true);
    if (
      stripeRuntime.mode !== "sandbox" || stripeRuntime.environment !== "test"
    ) {
      return json({
        ok: false,
        code: "stripe_connect_guardian_review_required",
      }, 403);
    }
    const teenId = assertUuid(payload.teen_id, "teen_id");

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
    if (!prepared?.provider_account_id) {
      return json({ ok: true, status: "not_started" });
    }

    const account = await stripeRuntime.stripe.v2.core.accounts.retrieve(
      prepared.provider_account_id,
      {
        include: [
          "configuration.recipient",
          "defaults",
          "identity",
          "requirements",
        ],
      },
    ) as unknown as V2RecipientAccount;
    if (
      account.id !== prepared.provider_account_id ||
      account.livemode !== false
    ) {
      throw new Error("stripe_guardian_account_response_mismatch");
    }

    const requirements = requirementsStatus(
      account.requirements?.entries ?? [],
    );
    const transfers = capabilityStatus(
      account.configuration?.recipient?.capabilities?.stripe_balance
        ?.stripe_transfers?.status,
    );
    const payouts = capabilityStatus(
      account.configuration?.recipient?.capabilities?.stripe_balance?.payouts
        ?.status,
    );
    const payoutsEnabled = payouts === "active";
    const detailsSubmitted = !["currently_due", "past_due"].includes(
      requirements,
    );
    const ready = detailsSubmitted && payoutsEnabled &&
      transfers === "active" &&
      requirements === "satisfied";
    const onboardingStatus = ready
      ? "complete"
      : requirements === "past_due" || transfers === "restricted" ||
          payouts === "restricted"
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
        p_charges_enabled: false,
        p_payouts_enabled: payoutsEnabled,
        p_transfers_capability_status: transfers,
        p_requirements_status: requirements,
        p_guardian_requirement_status: ready
          ? "provider_managed_satisfied"
          : "provider_managed_required",
        p_disabled_reason_code: requirements === "past_due"
          ? "requirements_past_due"
          : transfers === "restricted" || payouts === "restricted"
          ? "recipient_capability_restricted"
          : null,
        p_country: account.identity?.country?.toUpperCase() ?? null,
        p_default_currency: account.defaults?.currency?.toUpperCase() ?? null,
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
