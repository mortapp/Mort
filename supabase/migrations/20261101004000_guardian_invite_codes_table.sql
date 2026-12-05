-- The current guardian_links invite RPC uses this private one-time code table.
-- The production baseline contains it, but the clean migration chain was
-- missing its foundation before 20261101004500_require_active_guardian_for_teen_access.
create table if not exists private.guardian_invite_codes (
  id uuid primary key default gen_random_uuid(),
  guardian_link_id uuid not null,
  teen_user_id uuid not null references auth.users(id) on delete cascade,
  code_sha256 text not null unique
    check (code_sha256 ~ '^[a-f0-9]{64}$'),
  invited_email text,
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default now()
);

do $$
declare
  guardian_link_relation regclass;
begin
  select case
    when link_table.relkind in ('r','p') then 'public.guardian_links'::regclass
    when connection_table.relkind in ('r','p') then 'public.guardian_connections'::regclass
    else null
  end
  into guardian_link_relation
  from (select 1) seed
  left join pg_class link_table
    on link_table.oid = to_regclass('public.guardian_links')
  left join pg_class connection_table
    on connection_table.oid = to_regclass('public.guardian_connections');
  if guardian_link_relation is null then
    raise exception 'guardian_link_base_table_required';
  end if;
  execute format(
    'alter table private.guardian_invite_codes add constraint guardian_invite_codes_guardian_link_fk foreign key (guardian_link_id) references %s(id) on delete CASCADE',
    guardian_link_relation
  );
end;
$$;


create index if not exists guardian_invite_codes_teen_consumed_idx
  on private.guardian_invite_codes(teen_user_id, consumed_at);
create index if not exists guardian_invite_codes_link_expiry_idx
  on private.guardian_invite_codes(guardian_link_id, expires_at);

alter table private.guardian_invite_codes enable row level security;
alter table private.guardian_invite_codes force row level security;
revoke all on table private.guardian_invite_codes from public, anon, authenticated;
grant select, insert, update, delete on table private.guardian_invite_codes to service_role;
