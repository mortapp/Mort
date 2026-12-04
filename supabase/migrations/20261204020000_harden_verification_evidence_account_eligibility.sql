-- Strengthen verification evidence authorization for future approved intake.
-- The false-by-default approval migration is already applied. This migration
-- keeps intake closed until approval and also requires an eligible, confirmed
-- teen/adult account for both Storage writes and evidence-bearing case inserts.
begin;

create or replace function private.reject_unapproved_verification_evidence()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.evidence_path is not null
     and not (
       exists (
         select 1
         from public.mort_release_control control
         where control.is_primary
           and control.real_document_collection
           and control.verification_intake_approved
           and not control.maintenance_mode
       )
       and exists (
         select 1
         from public.profiles profile
         join auth.users account on account.id = profile.id
         where profile.id = (select auth.uid())
           and profile.role::text in ('teen', 'adult')
           and profile.account_status in ('pending', 'active')
           and profile.date_of_birth is not null
           and extract(year from age(current_date, profile.date_of_birth)) >= 13
           and account.email_confirmed_at is not null
       )
     ) then
    raise exception 'document_collection_unavailable'
      using errcode = '42501';
  end if;
  return new;
end;
$function$;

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
    and exists (
      select 1
      from public.profiles profile
      join auth.users account on account.id = profile.id
      where profile.id = (select auth.uid())
        and profile.role::text in ('teen', 'adult')
        and profile.account_status in ('pending', 'active')
        and profile.date_of_birth is not null
        and extract(year from age(current_date, profile.date_of_birth)) >= 13
        and account.email_confirmed_at is not null
    )
    and name ~ (
      '^' || (select auth.uid())::text
      || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|png|heic|webp|pdf)$'
    )
  )
);

commit;
