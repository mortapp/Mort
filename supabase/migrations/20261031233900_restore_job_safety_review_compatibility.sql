-- Restore the job safety-review contract from the protected production
-- baseline before later visibility policies and RPCs consume it.
-- Existing records are not auto-approved.
begin;

alter table public.jobs
  add column if not exists safety_review_status text not null default 'pending';

do $constraints$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.jobs'::regclass
      and conname = 'jobs_safety_review_status_check'
  ) then
    alter table public.jobs
      add constraint jobs_safety_review_status_check
      check (
        safety_review_status = any (
          array['pending', 'approved', 'rejected', 'flagged']::text[]
        )
      );
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.jobs'::regclass
      and conname = 'jobs_check2'
  ) then
    alter table public.jobs
      add constraint jobs_check2
      check (
        status::text <> 'open'
        or safety_review_status = 'approved'
      );
  end if;
end;
$constraints$;

comment on column public.jobs.safety_review_status is
  'Server-reviewed safety state. New jobs default to pending and cannot be opened until explicitly approved.';

commit;
