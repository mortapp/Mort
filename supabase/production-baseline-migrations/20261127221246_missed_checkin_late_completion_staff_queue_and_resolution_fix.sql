-- One resolution notice per person, however many escalation notices they received
create or replace function private.resolve_missed_checkin(p_checkin uuid, p_resolution text)
returns void
language plpgsql security definer set search_path = ''
as $fn$
declare v_event private.missed_checkin_events%rowtype; v_name text; rec record;
begin
  select * into v_event from private.missed_checkin_events where checkin_id = p_checkin for update;
  if not found or v_event.status = 'resolved' then return; end if;
  update private.missed_checkin_events
     set status = 'resolved', resolution = p_resolution, resolved_at = now(), updated_at = now()
   where id = v_event.id;
  select coalesce(display_name, 'The teen') into v_name from public.profiles where id = v_event.teen_user_id;
  for rec in
    select n.recipient_user_id as uid, 'resolved' as role
    from private.missed_checkin_notifications n
    where n.checkin_id = p_checkin and n.recipient_role not in ('teen','staff') and n.stage in (1,2)
    group by n.recipient_user_id
  loop
    perform private.mort_checkin_notify(p_checkin, 3::smallint, rec.uid, rec.role, 'missed_checkin_resolved',
      'Check-in received', v_name || ' has now completed the safety check-in you were notified about.',
      jsonb_build_object('event','missed_checkin_resolved','checkin_id',p_checkin,'job_id',v_event.job_id));
  end loop;
end;
$fn$;
revoke all on function private.resolve_missed_checkin(uuid, text) from public, anon, authenticated;

-- Teen can still check in after a miss; doing so resolves the event
create or replace function public.complete_active_job_checkin(p_checkin_id uuid, p_client_request_id uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  user_id uuid := auth.uid();
  completed_id uuid;
  completed_at_value timestamptz;
  was_missed boolean := false;
begin
  if user_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if private.current_role() <> 'teen'::public.mort_role or not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_teen_account_required');
  end if;
  if p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'client_request_id_required');
  end if;

  update public.job_safety_checkins
  set status = 'completed', completed_at = now()
  where id = p_checkin_id
    and teen_user_id = user_id
    and status in ('scheduled', 'missed')
  returning id, completed_at, (missed_at is not null) into completed_id, completed_at_value, was_missed;

  if completed_id is not null and was_missed then
    perform private.resolve_missed_checkin(completed_id, 'teen_checked_in');
  end if;

  if completed_id is null then
    select id, completed_at into completed_id, completed_at_value
    from public.job_safety_checkins
    where id = p_checkin_id and teen_user_id = user_id and status = 'completed';
  end if;
  if completed_id is null then
    return jsonb_build_object('ok', false, 'code', 'active_checkin_not_found');
  end if;
  return jsonb_build_object(
    'ok', true, 'checkin_id', completed_id, 'completed_at', completed_at_value
  );
end;
$function$;

do $m$
declare v_def text; v_old constant text := 'and c.status = ''scheduled''';
begin
  v_def := pg_get_functiondef('public.get_my_active_job_checkins()'::regprocedure);
  if (length(v_def) - length(replace(v_def, v_old, ''))) <> length(v_old) then
    raise exception 'get_my_active_job_checkins anchor not found exactly once';
  end if;
  execute replace(v_def, v_old, 'and c.status in (''scheduled'', ''missed'')');
end $m$;

-- Staff queue
create or replace function public.mort_admin_list_missed_checkin_events_v1(p_status text default null, p_limit integer default 50)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if not private.has_staff_role(array['admin','moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'staff_required');
  end if;
  if p_status is not null and p_status not in ('open','acknowledged','resolved') then
    return jsonb_build_object('ok', false, 'code', 'invalid_status');
  end if;
  return jsonb_build_object('ok', true, 'events', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', e.id, 'checkin_id', e.checkin_id, 'job_id', e.job_id, 'job_title', j.title,
      'teen_display_name', p.display_name, 'missed_at', e.missed_at, 'stage', e.stage,
      'status', e.status, 'resolution', e.resolution, 'safety_status', e.safety_status,
      'staff_queued_at', e.staff_queued_at, 'review_note', e.review_note,
      'notified', coalesce((select jsonb_agg(jsonb_build_object('role', n.recipient_role, 'stage', n.stage, 'result', n.result, 'at', n.attempted_at) order by n.attempted_at)
                            from private.missed_checkin_notifications n where n.checkin_id = e.checkin_id and n.recipient_role <> 'staff'), '[]'::jsonb)
    ) order by e.missed_at desc)
    from (select * from private.missed_checkin_events x
          where p_status is null or x.status = p_status
          order by x.missed_at desc
          limit least(greatest(coalesce(p_limit, 50), 1), 200)) e
    left join public.jobs j on j.id = e.job_id
    left join public.profiles p on p.id = e.teen_user_id
  ), '[]'::jsonb));
end;
$function$;

create or replace function public.mort_admin_review_missed_checkin_event_v1(p_event_id uuid, p_action text, p_note text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_actor uuid := auth.uid(); v_note text := nullif(btrim(p_note), ''); v_event private.missed_checkin_events%rowtype;
begin
  if not private.has_staff_role(array['admin','moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'staff_required');
  end if;
  if p_action not in ('acknowledge','resolve') then
    return jsonb_build_object('ok', false, 'code', 'invalid_action');
  end if;
  if p_action = 'resolve' and (v_note is null or char_length(v_note) not between 5 and 500) then
    return jsonb_build_object('ok', false, 'code', 'note_required');
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    return jsonb_build_object('ok', false, 'code', 'note_required');
  end if;
  select * into v_event from private.missed_checkin_events where id = p_event_id for update;
  if not found then return jsonb_build_object('ok', false, 'code', 'event_not_found'); end if;
  if v_event.status = 'resolved' then return jsonb_build_object('ok', false, 'code', 'event_already_resolved'); end if;
  update private.missed_checkin_events
     set status = case p_action when 'acknowledge' then 'acknowledged' else 'resolved' end,
         resolution = case p_action when 'resolve' then 'staff_resolved' else resolution end,
         resolved_at = case p_action when 'resolve' then now() else resolved_at end,
         reviewed_by = v_actor, review_note = coalesce(v_note, review_note), updated_at = now()
   where id = p_event_id;
  insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
  values (v_actor, 'missed_checkin_' || p_action, 'missed_checkin_event', p_event_id::text, v_note,
          jsonb_build_object('checkin_id', v_event.checkin_id));
  return jsonb_build_object('ok', true, 'event_id', p_event_id, 'status', case p_action when 'acknowledge' then 'acknowledged' else 'resolved' end);
end;
$function$;

revoke all on function public.mort_admin_list_missed_checkin_events_v1(text, integer) from public, anon;
revoke all on function public.mort_admin_review_missed_checkin_event_v1(uuid, text, text) from public, anon;
grant execute on function public.mort_admin_list_missed_checkin_events_v1(text, integer) to authenticated;
grant execute on function public.mort_admin_review_missed_checkin_event_v1(uuid, text, text) to authenticated;
