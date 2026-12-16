# SECURITY DEFINER live catalog recheck — 2026-12-16

## Scope and method

Read-only catalog queries against production project `jxbnrkasktbhtiujkhay` inspected `pg_proc`, `pg_namespace`, function ACLs, `proconfig`, and selected function bodies. No user rows or production controls were changed. Counts are a current inventory signal; they are not an authorization verdict for every RPC.

## Current inventory

| Check | Result |
|---|---:|
| `SECURITY DEFINER` functions in `public` and `private` | 248 |
| Authenticated-callable `SECURITY DEFINER` functions | 159 |
| Of those: in `public` | 126 |
| Of those: in `private` | 33 |
| Anonymous-callable `SECURITY DEFINER` functions | 0 |
| Functions missing an explicit `search_path` setting | 0 |

The previously reported count of 70 public authenticated-callable functions is stale. The catalog has drifted to 126. This is not itself evidence of a vulnerability, but the old 70-function inventory cannot be treated as complete. The 2026-11-22 static baseline inventory also predates current production definitions.

## Individually inspected caller-boundary exceptions

Two authenticated-callable public functions did not contain a direct `auth.uid()` or one of the recognized local role helper calls, so their bodies and call paths were inspected:

- `public.get_runtime_feature_status()` is read-only. It returns fail-closed runtime flags, including marketplace and payment availability, and does not expose user or payment records. It is intentionally callable without a user identity.
- `public.create_support_ticket(text,text)` delegates to `public.create_support_conversation(...)`. The callee requires `auth.uid()` and an active support caller, validates category/source/content, requires a client request ID, verifies linked-subject authorization, uses an advisory lock for idempotency, and applies a rate limit. Its ACL grants `EXECUTE` to `authenticated` and `service_role`, not `anon` or `PUBLIC`.

Both definitions have an empty pinned search path. These targeted findings do not replace role-based execution tests for the remaining functions.

## Remaining audit work

The other 157 authenticated-callable definers still need an individually maintained review linking each function to its intended caller, data scope, grants, call graph, ownership/IDOR checks, abuse controls, and a real persona test. The current inventory establishes zero anonymous execution and explicit search paths, but does not prove correct authorization for every authenticated caller. Keep production approval pending until that review and the corresponding hosted authorization suite are complete.
