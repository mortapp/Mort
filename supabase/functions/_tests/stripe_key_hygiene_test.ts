import { assertEquals, assertThrows } from "jsr:@std/assert@1";
import {
  createStripeClient,
  STRIPE_API_VERSION,
  stripeSecretKeyMatchesEnvironment,
} from "../_shared/stripe.ts";

const rkTest = ["rk_test", "_fixture_key"].join("");
const skTest = ["sk_test", "_fixture_key"].join("");
const rkLive = ["rk_live", "_fixture_key"].join("");
const skLive = ["sk_live", "_fixture_key"].join("");
const pkTest = ["pk_test", "_fixture_key"].join("");
const pkLive = ["pk_live", "_fixture_key"].join("");

Deno.test("restricted and secret test keys match the test environment", () => {
  assertEquals(stripeSecretKeyMatchesEnvironment(rkTest, "test"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment(skTest, "test"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment(rkLive, "test"), false);
  assertEquals(stripeSecretKeyMatchesEnvironment(skLive, "test"), false);
});

Deno.test("restricted and secret live keys match the live environment", () => {
  assertEquals(stripeSecretKeyMatchesEnvironment(rkLive, "live"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment(skLive, "live"), true);
  assertEquals(stripeSecretKeyMatchesEnvironment(rkTest, "live"), false);
  assertEquals(stripeSecretKeyMatchesEnvironment(pkTest, "test"), false);
});

Deno.test("server Stripe clients pin the shared API version", () => {
  const client = createStripeClient(skTest);
  assertEquals(STRIPE_API_VERSION, "2026-11-18.endive");
  assertEquals(typeof client.paymentIntents.retrieve, "function");
});

Deno.test("publishable keys are never accepted as server secrets", () => {
  assertEquals(stripeSecretKeyMatchesEnvironment(pkLive, "live"), false);
  assertThrows(() => {
    if (!stripeSecretKeyMatchesEnvironment(pkTest, "test")) {
      throw new Error("stripe_key_mode_mismatch");
    }
  });
});
