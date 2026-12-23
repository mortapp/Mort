import type Stripe from "npm:stripe@23.2.0";
import { PublicError } from "./stripe.ts";

export type PreparedReversal = {
  existing?: boolean;
  reversal_record_id: string;
  provider_transfer_id: string;
  provider_reversal_id?: string | null;
  amount_cents: number;
  currency_code: string;
  status: string;
  idempotency_key: string;
};

export function classifyReversalFailure(error: unknown) {
  const code = typeof error === "object" && error && "code" in error
    ? String((error as { code?: string }).code ?? "")
    : "";
  const unrecovered = [
    "balance_insufficient",
    "insufficient_funds",
    "transfer_reversal_insufficient_funds",
  ].includes(code);
  return {
    unrecovered,
    failure_code: /^[a-z0-9_]{2,80}$/.test(code) ? code : "transfer_reversal_failed",
  };
}

export async function createTransferReversal(
  stripe: Pick<Stripe, "transfers">,
  prepared: PreparedReversal,
  environment: "test" | "live",
) {
  if (prepared.existing && prepared.provider_reversal_id) {
    return {
      duplicate: true as const,
      reversal: {
        id: prepared.provider_reversal_id,
        amount: prepared.amount_cents,
      },
    };
  }
  if (!/^tr_[A-Za-z0-9]+$/.test(prepared.provider_transfer_id)) {
    throw new PublicError("provider_transfer_reference_required", 400);
  }
  if (!Number.isSafeInteger(prepared.amount_cents) || prepared.amount_cents <= 0) {
    throw new PublicError("reversal_amount_invalid", 400);
  }
  const reversal = await stripe.transfers.createReversal(
    prepared.provider_transfer_id,
    {
      amount: prepared.amount_cents,
      metadata: {
        mort_environment: environment,
        mort_reversal_ref: prepared.reversal_record_id,
      },
    },
    { idempotencyKey: prepared.idempotency_key },
  );
  if (
    reversal.amount !== prepared.amount_cents ||
    reversal.transfer !== prepared.provider_transfer_id
  ) {
    throw new PublicError("transfer_reversal_provider_mismatch", 502);
  }
  return { duplicate: false as const, reversal };
}
