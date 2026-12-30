# Mobile audit

Date: 2026-12-30  
Base inspected: PR #155 `7d875a3a`

## Role flows

| Role | Flow | Status | Notes |
|---|---|---|---|
| Teen | Profile and avatar edit | IMPLEMENTED BUT UNVERIFIED | Editor is wired. Persistence depends on pending `update_my_profile`. |
| Teen | Jobs, applications, proof, messages | IMPLEMENTED BUT UNVERIFIED | Present on the integrated line. Device journey not re-run here. |
| Teen | Earnings and payment history | IMPLEMENTED BUT UNVERIFIED | Server-backed history is wired. Pending financial-history RPC is not on production. |
| Adult | Profile edit and applicant actions | IMPLEMENTED BUT UNVERIFIED | Profile editor wired. Applicant accept/decline already used production v3 actions. |
| Guardian | Link, unlink, oversight | IMPLEMENTED BUT UNVERIFIED | Invite parser accepts both response shapes. |
| Guardian | Per-application approve/decline | NOT APPLICABLE | Production contract is a linked-guardian gate, not a separate decision RPC. Inventing that permission was refused. |
| Staff | Report and verification queues | IMPLEMENTED BUT UNVERIFIED | Integrated line already uses `safety_reports` and `verification_cases`. |
| Staff | Job reject and review approve | IMPLEMENTED BUT UNVERIFIED | Pending RPCs added and exercised on local Postgres. |
| Staff | Review reject/remove | INCOMPLETE | Production `reviews` constraint requires `approved` and rating-only rows. |

## Cross-PR impact

- PR #156 adds isolated QA Supabase build flags. Not merged into this branch.
- PR #152 head `2eac91e9` repairs local support runtime for Stripe regression. No Flutter contract change.
- mort-web PR #51 aligns web reads with `safety_reports` and production proof actions. mort-web PR #49 was updated on 2026-12-30 and still refuses the production Supabase project outside production hosting.

## Design

No later owner decision on the integrated line replaced the neon-green request. Accent token is `#00FF88`.
