-- Restore the production job_assignments table in the generic clean-reset
-- schema before participant RLS migrations reference it. The protected
-- production baseline uses a physical public.job_applications table; the
-- generic app schema exposes public.job_applications as a security-invoker
-- view over public.applications. The FK therefore targets the correct
-- underlying relation for each schema shape.

begin;

create table if not exists public.job_assignments (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null,
  application_id uuid not null,
  teen_user_id uuid not null,
  adult_user_id uuid not null,
  status text not null default 'accepted',
  agreed_amount numeric(10,2) not null,
  accepted_at timestamptz not null default now(),
  started_at timestamptz,
  completed_by_teen_at timestamptz,
  completed_by_adult_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  constraint job_assignments_agreed_amount_check
    check (agreed_amount > 0),
  constraint job_assignments_status_check
    check (status in (
      'accepted',
      'in_progress',
      'awaiting_confirmation',
      'completed',
      'cancelled',
      'disputed'
    ))
);

do $constraints$
declare
  v_application_relation text;
  v_application_kind "char";
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.job_assignments'::regclass
      and conname = 'job_assignments_job_id_fkey'
  ) then
    alter table public.job_assignments
      add constraint job_assignments_job_id_fkey
      foreign key (job_id) references public.jobs(id) on delete restrict;
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.job_assignments'::regclass
      and conname = 'job_assignments_teen_user_id_fkey'
  ) then
    alter table public.job_assignments
      add constraint job_assignments_teen_user_id_fkey
      foreign key (teen_user_id) references public.profiles(id) on delete restrict;
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.job_assignments'::regclass
      and conname = 'job_assignments_adult_user_id_fkey'
  ) then
    alter table public.job_assignments
      add constraint job_assignments_adult_user_id_fkey
      foreign key (adult_user_id) references public.profiles(id) on delete restrict;
  end if;

  select c.relkind into v_application_kind
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relname = 'job_applications';

  if v_application_kind = 'r' or v_application_kind = 'p' then
    v_application_relation := 'public.job_applications';
  elsif to_regclass('public.applications') is not null then
    v_application_relation := 'public.applications';
  else
    raise exception 'job_assignments_application_relation_missing';
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.job_assignments'::regclass
      and conname = 'job_assignments_application_id_fkey'
  ) then
    execute format(
      'alter table public.job_assignments add constraint job_assignments_application_id_fkey foreign key (application_id) references %s(id) on delete restrict',
      v_application_relation
    );
  end if;
end;
$constraints$;

create unique index if not exists job_assignments_application_id_key
  on public.job_assignments(application_id);
create unique index if not exists job_assignments_job_id_key
  on public.job_assignments(job_id);
create index if not exists idx_assignments_adult
  on public.job_assignments(adult_user_id, status);
create index if not exists idx_assignments_teen
  on public.job_assignments(teen_user_id, status);

alter table public.job_assignments enable row level security;
alter table public.job_assignments force row level security;

revoke all on table public.job_assignments from public, anon, authenticated, service_role;
grant select on table public.job_assignments to authenticated;
grant all on table public.job_assignments to service_role;

drop policy if exists assignments_select_parties on public.job_assignments;
create policy assignments_select_parties
on public.job_assignments
for select
to authenticated
using (
  teen_user_id = (select auth.uid())
  or adult_user_id = (select auth.uid())
);

comment on table public.job_assignments is
  'Production-compatible assignment table restored for the generic clean-reset migration chain. Assignment writes remain server/RPC controlled.';

commit;
