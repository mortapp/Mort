-- Restore the production release-control contract in the generic
-- clean-reset chain before marketplace RPCs depend on it. The disposable
-- database is seeded closed; production release-control values are never
-- copied or changed by this migration.

begin;

create table if not exists public.mort_release_control (
  is_primary boolean primary key default true,
  release_mode text not null,
  maintenance_mode boolean not null default false,
  public_marketplace_enabled boolean not null default false,
  real_document_collection boolean not null default false,
  updated_at timestamptz not null default now(),
  constraint mort_release_control_is_primary_check check (is_primary),
  constraint mort_release_control_release_mode_check
    check (release_mode in ('production_public', 'unconfigured'))
);

alter table public.mort_release_control enable row level security;

drop policy if exists mort_release_control_public_status_read
  on public.mort_release_control;
create policy mort_release_control_public_status_read
on public.mort_release_control
for select
to anon, authenticated
using (is_primary);

revoke all on table public.mort_release_control
  from public, anon, authenticated, service_role;
grant select on table public.mort_release_control to anon, authenticated;
grant select, update on table public.mort_release_control to service_role;

insert into public.mort_release_control (
  is_primary,
  release_mode,
  maintenance_mode,
  public_marketplace_enabled,
  real_document_collection,
  updated_at
)
values (true, 'unconfigured', true, false, false, now())
on conflict (is_primary) do nothing;

comment on table public.mort_release_control is
  'MORT runtime release control. Generic clean-reset seeds only a closed unconfigured row; public launch and document collection require a separate reviewed activation.';

commit;
