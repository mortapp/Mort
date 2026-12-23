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
