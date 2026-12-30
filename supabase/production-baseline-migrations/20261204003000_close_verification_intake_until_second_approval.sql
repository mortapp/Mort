-- Close new identity-document intake until a second approval bit is set.
-- Does not change real_document_collection, marketplace flags, Stripe controls,
-- or the live get_release_mode_status / get_runtime_feature_status bodies.
-- Existing verification rows are not updated. New evidence inserts fail closed.

alter table public.mort_release_control
  add column if not exists verification_intake_approved boolean not null default false;

comment on column public.mort_release_control.verification_intake_approved is
  'Second approval required before new verification evidence can be stored. False closes intake even when real_document_collection is true.';

create or replace function private.reject_unapproved_verification_evidence()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.evidence_path is not null
     and not exists (
       select 1
       from public.mort_release_control control
       where control.is_primary
         and control.real_document_collection
         and control.verification_intake_approved
         and not control.maintenance_mode
     ) then
    raise exception 'document_collection_unavailable'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.reject_unapproved_verification_evidence()
from public, anon, authenticated;

drop trigger if exists verification_cases_intake_gate on public.verification_cases;
create trigger verification_cases_intake_gate
before insert on public.verification_cases
for each row execute function private.reject_unapproved_verification_evidence();

drop policy if exists mort_verification_evidence_intake_gate on storage.objects;
create policy mort_verification_evidence_intake_gate
on storage.objects
as restrictive
for insert
to authenticated
with check (
  bucket_id <> 'verification-evidence'
  or (
    exists (
      select 1
      from public.mort_release_control control
      where control.is_primary
        and control.real_document_collection
        and control.verification_intake_approved
        and not control.maintenance_mode
    )
    and name ~ (
      '^' || (select auth.uid())::text
      || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|png|heic|webp|pdf)$'
    )
  )
);
