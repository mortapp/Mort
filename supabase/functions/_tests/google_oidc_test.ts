import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { bearerToken, verifyGoogleOidcToken } from "../_shared/google_oidc.ts";

function b64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function b64urlJson(value: unknown): string {
  return b64url(new TextEncoder().encode(JSON.stringify(value)));
}

async function signedToken(claims: Record<string, unknown>) {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const jwk = await crypto.subtle.exportKey("jwk", pair.publicKey);
  const header = b64urlJson({ alg: "RS256", kid: "test-kid", typ: "JWT" });
  const payload = b64urlJson(claims);
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    pair.privateKey,
    new TextEncoder().encode(`${header}.${payload}`),
  ));
  return {
    token: `${header}.${payload}.${b64url(signature)}`,
    keys: [{ kid: "test-kid", kty: "RSA", n: jwk.n, e: jwk.e }],
  };
}

Deno.test("bearerToken reads a Bearer authorization header", () => {
  const request = new Request("https://example.test", { headers: { authorization: "Bearer abc.def.ghi" } });
  assertEquals(bearerToken(request), "abc.def.ghi");
  assertEquals(bearerToken(new Request("https://example.test")), null);
});

Deno.test("verifyGoogleOidcToken accepts a valid Google-shaped token", async () => {
  const { token, keys } = await signedToken({
    iss: "https://accounts.google.com",
    aud: "https://example.test/rtdn",
    exp: Math.floor(Date.now() / 1000) + 600,
    email: "push@example.test",
    email_verified: true,
  });
  const claims = await verifyGoogleOidcToken(token, "https://example.test/rtdn", "push@example.test", async () => keys);
  assertEquals(claims.email, "push@example.test");
});

Deno.test("verifyGoogleOidcToken rejects a wrong audience", async () => {
  const { token, keys } = await signedToken({
    iss: "https://accounts.google.com",
    aud: "https://other.test",
    exp: Math.floor(Date.now() / 1000) + 600,
  });
  await assertRejects(
    () => verifyGoogleOidcToken(token, "https://example.test/rtdn", null, async () => keys),
    Error,
    "oidc_bad_audience",
  );
});

Deno.test("verifyGoogleOidcToken rejects a tampered signature", async () => {
  const { token, keys } = await signedToken({
    iss: "https://accounts.google.com",
    aud: "https://example.test/rtdn",
    exp: Math.floor(Date.now() / 1000) + 600,
  });
  const tampered = `${token.slice(0, -2)}aa`;
  await assertRejects(
    () => verifyGoogleOidcToken(tampered, "https://example.test/rtdn", null, async () => keys),
  );
});
