import {
  isSupportSchemaReady,
  supportUnavailablePayload,
} from "../_shared/support_schema_gate.ts";

function assertEqual(actual: unknown, expected: unknown, message: string) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(message);
  }
}

Deno.test("support schema readiness defaults closed", () => {
  assertEqual(
    isSupportSchemaReady(undefined),
    false,
    "undefined must stay closed",
  );
  assertEqual(isSupportSchemaReady(""), false, "empty value must stay closed");
  assertEqual(isSupportSchemaReady("false"), false, "false must stay closed");
  assertEqual(isSupportSchemaReady(" true "), true, "trimmed true must open");
  assertEqual(isSupportSchemaReady("TRUE"), true, "true is case insensitive");
});

Deno.test("disabled support returns a safe contact fallback", () => {
  assertEqual(
    supportUnavailablePayload(),
    {
      ok: false,
      code: "support_temporarily_unavailable",
      contact_email: "support@mortapp.org",
    },
    "disabled support must provide a safe fallback",
  );
});

Deno.test("support readiness guard runs before body parsing and database contexts", () => {
  const runtime = Deno.readTextFileSync(
    new URL("../_shared/support_runtime.ts", import.meta.url),
  );
  const gate = runtime.indexOf(
    'if (!isSupportSchemaReady(Deno.env.get("SUPPORT_SCHEMA_READY")))',
  );
  const bodyRead = runtime.indexOf("const body = await readBody(request);");
  const userContext = runtime.indexOf("await userContext(request, traceId)");
  const internalContext = runtime.indexOf(
    "await internalContext(request, traceId)",
  );

  if (gate < 0 || bodyRead < 0 || userContext < 0 || internalContext < 0) {
    throw new Error(
      "support readiness gate or guarded operation boundary is missing",
    );
  }
  if (!(gate < bodyRead && gate < userContext && gate < internalContext)) {
    throw new Error(
      "support schema readiness must be checked before every database-backed operation",
    );
  }
  if (!runtime.includes("return reply(supportUnavailablePayload(), 503);")) {
    throw new Error("support schema not ready must return a 503 fallback");
  }
});

Deno.test("support evidence URL checks schema readiness before authentication, RPC, or privileged Storage access", () => {
  const endpoint = Deno.readTextFileSync(
    new URL("../support-evidence-url/index.ts", import.meta.url),
  );
  const methodGuard = endpoint.indexOf('if (request.method !== "POST")');
  const schemaGate = endpoint.indexOf(
    'if (!isSupportSchemaReady(Deno.env.get("SUPPORT_SCHEMA_READY")))',
  );
  const tokenRead = endpoint.indexOf('request.headers.get("authorization")');
  const evidenceRead = endpoint.indexOf("await readJson(request)");
  const authorizationRpc = endpoint.indexOf('"authorize_support_evidence_url"');
  const signedUrl = endpoint.indexOf(".createSignedUrl(");
  if (
    [
      methodGuard,
      schemaGate,
      tokenRead,
      evidenceRead,
      authorizationRpc,
      signedUrl,
    ].some((value) => value < 0)
  ) {
    throw new Error(
      "support evidence endpoint is missing a required authorization or readiness boundary",
    );
  }
  if (
    !(methodGuard < schemaGate && schemaGate < tokenRead &&
      schemaGate < evidenceRead && schemaGate < authorizationRpc &&
      schemaGate < signedUrl)
  ) {
    throw new Error(
      "support evidence readiness must be checked before auth, body, RPC, and privileged Storage operations",
    );
  }
  if (
    !endpoint.includes(
      "return response(supportUnavailablePayload(), 503, traceId);",
    )
  ) {
    throw new Error(
      "support evidence must fail closed with the canonical unavailable response",
    );
  }
});
