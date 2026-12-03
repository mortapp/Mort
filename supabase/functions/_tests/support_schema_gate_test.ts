import { assertEquals } from "jsr:@std/assert@1";
import {
  isSupportSchemaReady,
  supportUnavailablePayload,
} from "../_shared/support_schema_gate.ts";

Deno.test("support schema readiness defaults closed", () => {
  assertEquals(isSupportSchemaReady(undefined), false);
  assertEquals(isSupportSchemaReady(""), false);
  assertEquals(isSupportSchemaReady("false"), false);
  assertEquals(isSupportSchemaReady(" true "), true);
  assertEquals(isSupportSchemaReady("TRUE"), true);
});

Deno.test("disabled support returns a safe contact fallback", () => {
  assertEquals(supportUnavailablePayload(), {
    ok: false,
    code: "support_temporarily_unavailable",
    contact_email: "support@mortapp.org",
  });
});
