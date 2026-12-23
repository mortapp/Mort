-- Strengthen verification evidence authorization for future approved intake.
-- The false-by-default approval migration is already applied. This migration
-- keeps intake closed until approval and requires an eligible, confirmed
-- age-eligible teen/adult/guardian account for Storage writes and evidence-bearing case inserts.

create or replace function private.can_collect_my_verification_evidence()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles profile
    join auth.users account on account.id = profile.id
    join public.mort_release_control control on control.is_primary
    where profile.id = (select auth.uid())
      and profile.account_status::text in ('pending', 'active')
      and profile.date_of_birth is not null
      and (
        (
          profile.role::text = 'teen'
          and extract(year from age(current_date, profile.date_of_birth)) between 13 and 17
        )
        or (
          profile.role::text in ('adult', 'guardian')
          and extract(year from age(current_date, profile.date_of_birth)) >= 18
        )
      )
      and account.email_confirmed_at is not null
      and control.real_document_collection
      and control.verification_intake_approved
      and not control.maintenance_mode
  );
$function$;

revoke all on function private.can_collect_my_verification_evidence()
  from public, anon;
grant execute on function private.can_collect_my_verification_evidence()
  to authenticated;

create or replace function private.reject_unapproved_verification_evidence()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.evidence_path is not null
     and not private.can_collect_my_verification_evidence() then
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
    (select private.can_collect_my_verification_evidence())
    and name ~ (
      '^' || (select auth.uid())::text
      || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|png|heic|webp|pdf)$'
    )
  )
);

-- Expose only effective document-intake readiness to authenticated clients.
-- Keep the existing release/runtime status RPCs unchanged; they are legacy
-- contracts and may still report the older real_document_collection flag.
create or replace function public.get_verification_intake_status_v1()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $function$
  select coalesce(
    (
      select jsonb_build_object(
        'ok', true,
        'real_document_collection', coalesce(control.real_document_collection, false),
        'verification_intake_approved', coalesce(control.verification_intake_approved, false),
        'maintenance_mode', coalesce(control.maintenance_mode, true),
        'document_collection_enabled',
          (
            coalesce(control.real_document_collection, false)
            and coalesce(control.verification_intake_approved, false)
            and not coalesce(control.maintenance_mode, true)
          )
      )
      from public.mort_release_control as control
      where control.is_primary
    ),
    jsonb_build_object(
      'ok', false,
      'real_document_collection', false,
      'verification_intake_approved', false,
      'maintenance_mode', true,
      'document_collection_enabled', false
    )
  );
$function$;

revoke all on function public.get_verification_intake_status_v1()
  from public, anon;
grant execute on function public.get_verification_intake_status_v1()
  to authenticated;

comment on function public.get_verification_intake_status_v1() is
  'Read-only effective identity-document intake status. Returns enabled only when real collection, independent approval and non-maintenance controls are all true.';
