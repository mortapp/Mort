begin;

-- Staff report status/severity changes must be atomic with an immutable audit event.
-- The internal function is not exposed through PostgREST; the public wrapper is
-- SECURITY INVOKER and delegates only after a caller-bound staff check.
create or replace function private.admin_update_safety_report_internal(
  p_report_id uuid,
  p_status text,
  p_severity text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_reason text := btrim(coalesce(p_reason, ''));
  v_before public.safety_reports%rowtype;
  v_after public.safety_reports%rowtype;
begin
  if v_actor is null
    or not private.has_staff_role(array['admin', 'moderator']::public.mort_role[])
  then
    return jsonb_build_object('ok', false, 'code', 'staff_required');
  end if;

  if p_report_id is null then
    return jsonb_build_object('ok', false, 'code', 'report_id_required');
  end if;

  if p_status is null or p_status not in ('open', 'triaged', 'investigating', 'resolved', 'dismissed') then
    return jsonb_build_object('ok', false, 'code', 'invalid_status');
  end if;

  if p_severity is null or p_severity not in ('low', 'normal', 'high', 'critical') then
    return jsonb_build_object('ok', false, 'code', 'invalid_severity');
  end if;

  if char_length(v_reason) < 10 or char_length(v_reason) > 1000 then
    return jsonb_build_object('ok', false, 'code', 'audit_reason_invalid');
  end if;

  select *
    into v_before
    from public.safety_reports
   where id = p_report_id
   for update;

  if not found then
    return jsonb_build_object('ok', false, 'code', 'report_not_found');
  end if;

  if v_before.status = p_status and v_before.severity = p_severity then
    return jsonb_build_object(
      'ok', true,
      'unchanged', true,
      'report_id', p_report_id,
      'status', v_before.status,
      'severity', v_before.severity
    );
  end if;

  update public.safety_reports
     set status = p_status,
         severity = p_severity,
         updated_at = now(),
         resolved_at = case
           when p_status in ('resolved', 'dismissed') then coalesce(resolved_at, now())
           else null
         end
   where id = p_report_id
   returning * into v_after;

  insert into public.admin_audit_log (
    actor_id,
    action,
    target_type,
    target_id,
    reason,
    metadata
  )
  values (
    v_actor,
    'safety_report_review_updated',
    'safety_report',
    p_report_id::text,
    v_reason,
    jsonb_build_object(
      'before', jsonb_build_object(
        'status', v_before.status,
        'severity', v_before.severity
      ),
      'after', jsonb_build_object(
        'status', v_after.status,
        'severity', v_after.severity
      )
    )
  );

  return jsonb_build_object(
    'ok', true,
    'unchanged', false,
    'report_id', p_report_id,
    'status', v_after.status,
    'severity', v_after.severity,
    'resolved_at', v_after.resolved_at
  );
end;
$function$;

revoke all on function private.admin_update_safety_report_internal(uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function private.admin_update_safety_report_internal(uuid, text, text, text)
  to authenticated;

create or replace function public.admin_update_safety_report_v1(
  p_report_id uuid,
  p_status text,
  p_severity text,
  p_reason text
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.admin_update_safety_report_internal(
    p_report_id,
    p_status,
    p_severity,
    p_reason
  );
$function$;

revoke all on function public.admin_update_safety_report_v1(uuid, text, text, text)
  from public, anon;
grant execute on function public.admin_update_safety_report_v1(uuid, text, text, text)
  to authenticated;

commit;
