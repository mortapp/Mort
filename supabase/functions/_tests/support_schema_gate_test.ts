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
  assertEqual(isSupportSchemaReady(undefined), false, "undefined must stay closed");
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
