-- Restore the production verification metadata table for generic clean
-- resets. This contains only case metadata and opaque private object paths;
-- no identity evidence or verification cases are seeded by this migration.
-- Production already has this table, so CREATE IF NOT EXISTS is a no-op there.

begin;

create table if not exists public.verification_cases (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  verification_type text not null,
  status public.mort_verification_status not null default 'not_started',
  provider text,
  provider_reference text,
  evidence_path text,
  reviewer_id uuid references public.profiles(id) on delete set null,
  reviewer_note text,
  submitted_at timestamptz,
  reviewed_at timestamptz,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  applicant_message text,
  constraint verification_cases_verification_type_check
    check (verification_type in (
      'age',
      'identity',
      'guardian_consent',
      'school_email',
      'school_id',
      'business'
    )),
  constraint verification_cases_applicant_message_length_check
    check (applicant_message is null or char_length(applicant_message) <= 500)
);

create index if not exists idx_verification_reviewer
  on public.verification_cases(reviewer_id);
create index if not exists idx_verification_user
  on public.verification_cases(user_id);

alter table public.verification_cases enable row level security;
alter table public.verification_cases force row level security;

revoke all on table public.verification_cases
  from public, anon, authenticated, service_role;
grant select, insert on table public.verification_cases to authenticated;
grant all on table public.verification_cases to service_role;

drop policy if exists verification_insert_owner on public.verification_cases;
create policy verification_insert_owner
on public.verification_cases
for insert
to authenticated
with check (
  user_id = (select auth.uid())
  and status = 'not_started'::public.mort_verification_status
  and reviewer_id is null
  and reviewed_at is null
);

-- The helper migration is timestamped later in the historical chain, but
-- this compatibility migration needs its authorization contract first.
create schema if not exists private;

create table if not exists private.user_roles (
  user_id uuid not null,
  role public.mort_role not null,
  granted_by uuid,
  granted_at timestamptz not null default now(),
  constraint user_roles_role_check
    check (role = any (array['admin'::public.mort_role, 'moderator'::public.mort_role]))
);

-- Create the exact least-privilege helper before this early RLS policy
-- references it. The later baseline helper migration re-applies the same
-- definition and does not broaden its permissions.
create or replace function private.has_staff_role(required_roles public.mort_role[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from private.user_roles ur
    where ur.user_id = (select auth.uid())
      and ur.role = any(required_roles)
  );
$function$;

revoke all on function private.has_staff_role(public.mort_role[])
  from public, anon;
grant execute on function private.has_staff_role(public.mort_role[])
  to authenticated, service_role;

drop policy if exists verification_select_owner_or_staff on public.verification_cases;
create policy verification_select_owner_or_staff
on public.verification_cases
for select
to authenticated
using (
  user_id = (select auth.uid())
  or private.has_staff_role(
    array['admin', 'moderator']::public.mort_role[]
  )
);

comment on table public.verification_cases is
  'Verification case metadata only. Raw identity documents remain in private Storage and are never stored in this table.';

commit;
