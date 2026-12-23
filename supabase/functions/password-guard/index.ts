import { createClient } from "npm:@supabase/supabase-js@2.110.1";
import { createPasswordGuardHandler } from "./handler.ts";

const supabaseUrl = Deno.env.get("SUPABASE_URL");
const anonKey = Deno.env.get("MORT_PUBLIC_API_KEY") ??
  Deno.env.get("SUPABASE_ANON_KEY");
const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
if (!supabaseUrl || !anonKey || !serviceRoleKey) {
  throw new Error("Supabase server environment is not configured.");
}

const admin = createClient(supabaseUrl, serviceRoleKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

// The database verifies attestations with the Vault secret
// `mort_password_attestation_secret`. Prefer an explicit function secret, and
// otherwise load the same Vault value through the service-role-only reader so
// the function and database can never drift. Missing secret => 503 (fail closed).
let attestationSecret = Deno.env.get("MORT_PASSWORD_ATTESTATION_SECRET");
if (!attestationSecret) {
  const { data, error } = await admin.rpc(
    "service_get_password_attestation_secret",
  );
  if (!error && typeof data === "string" && data.length >= 32) {
    attestationSecret = data;
  }
}

Deno.serve(createPasswordGuardHandler({
  supabaseUrl,
  anonKey,
  attestationSecret,
  consumeSignupQuota: async (bucketKey, limit, windowSeconds) => {
    const { data, error } = await admin.rpc(
      "mort_consume_password_guard_rate_limit",
      {
        p_bucket_key: bucketKey,
        p_limit: limit,
        p_window_seconds: windowSeconds,
      },
    );
    if (error) throw error;
    return data === true;
  },
}));
