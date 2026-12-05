-- The current guardian_links invite RPC uses this private one-time code table.
-- The production baseline contains it, but the clean migration chain was
-- missing its foundation before 20261101004500_require_active_guardian_for_teen_access.
create table if not exists private.guardian_invite_codes (
  id uuid primary key default gen_random_uuid(),
  guardian_link_id uuid not null references public.guardian_connections(id) on delete cascade,
  teen_user_id uuid not null references auth.users(id) on delete cascade,
  code_sha256 text not null unique
    check (code_sha256 ~ '^[a-f0-9]{64}$'),
  invited_email text,
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists guardian_invite_codes_teen_consumed_idx
  on private.guardian_invite_codes(teen_user_id, consumed_at);
create index if not exists guardian_invite_codes_link_expiry_idx
  on private.guardian_invite_codes(guardian_link_id, expires_at);

alter table private.guardian_invite_codes enable row level security;
alter table private.guardian_invite_codes force row level security;
revoke all on table private.guardian_invite_codes from public, anon, authenticated;
grant select, insert, update, delete on table private.guardian_invite_codes to service_role;
