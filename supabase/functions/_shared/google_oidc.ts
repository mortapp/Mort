export type GoogleOidcClaims = {
  iss?: string;
  aud?: string | string[];
  exp?: number;
  email?: string;
  email_verified?: boolean;
};

type GoogleJwk = { kid?: string; kty?: string; n?: string; e?: string; alg?: string };

const googleIssuers = new Set(["https://accounts.google.com", "accounts.google.com"]);

function decodeJson(part: string): Record<string, unknown> {
  const padded = part.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (part.length % 4)) % 4);
  return JSON.parse(atob(padded)) as Record<string, unknown>;
}

function decodeBytes(part: string): Uint8Array<ArrayBuffer> {
  const padded = part.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (part.length % 4)) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
  return bytes;
}

function audienceMatches(aud: string | string[] | undefined, expected: string): boolean {
  if (typeof aud === "string") return aud === expected;
  return Array.isArray(aud) && aud.includes(expected);
}

export async function fetchGoogleJwks(): Promise<GoogleJwk[]> {
  const response = await fetch("https://www.googleapis.com/oauth2/v3/certs");
  if (!response.ok) throw new Error("oidc_certs_unavailable");
  const body = await response.json() as { keys?: GoogleJwk[] };
  return Array.isArray(body.keys) ? body.keys : [];
}

export async function verifyGoogleOidcToken(
  token: string,
  audience: string,
  expectedEmail: string | null,
  loadKeys: () => Promise<GoogleJwk[]> = fetchGoogleJwks,
): Promise<GoogleOidcClaims> {
  const parts = token.split(".");
  if (parts.length !== 3) throw new Error("oidc_malformed");
  const header = decodeJson(parts[0]);
  const claims = decodeJson(parts[1]) as GoogleOidcClaims;
  if (header.alg !== "RS256" || typeof header.kid !== "string") throw new Error("oidc_unsupported_alg");
  if (!googleIssuers.has(String(claims.iss ?? ""))) throw new Error("oidc_bad_issuer");
  if (!audienceMatches(claims.aud, audience)) throw new Error("oidc_bad_audience");
  if (typeof claims.exp !== "number" || claims.exp * 1000 <= Date.now()) throw new Error("oidc_expired");
  if (expectedEmail && (claims.email !== expectedEmail || claims.email_verified !== true)) {
    throw new Error("oidc_bad_subject");
  }

  const jwk = (await loadKeys()).find((key) => key.kid === header.kid && key.kty === "RSA" && key.n && key.e);
  if (!jwk) throw new Error("oidc_unknown_kid");
  const key = await crypto.subtle.importKey(
    "jwk",
    { kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256", ext: true },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    key,
    decodeBytes(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  if (!ok) throw new Error("oidc_bad_signature");
  return claims;
}

export function bearerToken(request: Request): string | null {
  const header = request.headers.get("authorization") ?? "";
  const match = header.match(/^Bearer\s+(.+)$/i);
  return match?.[1]?.trim() || null;
}
