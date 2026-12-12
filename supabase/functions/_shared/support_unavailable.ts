const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, apikey, content-type, x-client-info, x-correlation-id",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "private, no-store",
};

export function supportSchemaReady() {
  return Deno.env.get("SUPPORT_SCHEMA_READY")?.trim().toLowerCase() === "true";
}

export function serveSupportUnavailable() {
  Deno.serve((request: Request) => {
    if (request.method === "OPTIONS") {
      return new Response("ok", { headers: corsHeaders });
    }
    return new Response(
      JSON.stringify({
        ok: false,
        code: "support_temporarily_unavailable",
        contact_email: "support@mortapp.org",
      }),
      {
        status: 503,
        headers: { ...corsHeaders, "content-type": "application/json" },
      },
    );
  });
}
