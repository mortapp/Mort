-- Bridge the generic application's legacy proof_uploads.application_id
-- model to the production assignment-scoped evidence model before participant
-- RLS is installed. On a production schema the column/FK already exist and
-- the guards make this a no-op for those objects.

begin;

alter table public.proof_uploads
  add column if not exists assignment_id uuid;

update public.proof_uploads proof
set assignment_id = assignment.id
from public.job_assignments assignment
where proof.assignment_id is null
  and proof.application_id = assignment.application_id;

do $constraint$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.proof_uploads'::regclass
      and conname = 'proof_uploads_assignment_id_fkey'
  ) then
    alter table public.proof_uploads
      add constraint proof_uploads_assignment_id_fkey
      foreign key (assignment_id)
      references public.job_assignments(id)
      on delete restrict;
  end if;
end;
$constraint$;

create index if not exists proof_uploads_assignment_status_idx
  on public.proof_uploads(assignment_id, status, created_at desc);

comment on column public.proof_uploads.assignment_id is
  'Assignment relationship used by production participant evidence RLS. Legacy rows without a matching assignment remain unreadable to non-staff participants.';

commit;
