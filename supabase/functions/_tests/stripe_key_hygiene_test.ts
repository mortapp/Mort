import { assertEquals, assertThrows } from "jsr:@std/assert@1";
import {
  createStripeClient,
  STRIPE_API_VERSION,
  stripeSecretKeyMatchesEnvironment,
} from "../_shared/stripe.ts";

Deno.test("restricted and secret test keys match the test environment", () => {
  assertEquals(stripeSecretKeyMatchesEnvironment("rk_test_fixture", "test"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment("sk_test_fixture", "test"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment("rk_live_fixture", "test"), false);
  assertEquals(stripeSecretKeyMatchesEnvironment("sk_live_fixture", "test"), false);
});

Deno.test("restricted and secret live keys match the live environment", () => {
  assertEquals(stripeSecretKeyMatchesEnvironment("rk_live_fixture", "live"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment("sk_live_fixture", "live"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment("rk_test_fixture", "live"), false);
  assertEquals(stripeSecretKeyMatchesEnvironment("pk_test_fixture", "test"), false);
});

Deno.test("server Stripe clients pin the shared API version", () => {
  const client = createStripeClient("sk_test_fixture");
  assertEquals(STRIPE_API_VERSION, "2026-11-18.endive");
  assertEquals(typeof client.paymentIntents.retrieve, "function");
});

Deno.test("publishable keys are never accepted as server secrets", () => {
  assertEquals(stripeSecretKeyMatchesEnvironment("pk_live_fixture", "live"), false);
  assertThrows(() => {
    if (!stripeSecretKeyMatchesEnvironment("pk_test_fixture", "test")) {
      throw new Error("stripe_key_mode_mismatch");
    }
  });
});
