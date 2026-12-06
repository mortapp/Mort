-- 1. Check-in columns and status
alter table public.job_safety_checkins
  add column if not exists reminder_sent_at timestamptz,
  add column if not exists missed_at timestamptz,
  add column if not exists escalation_stage smallint not null default 0;
alter table public.job_safety_checkins drop constraint if exists job_safety_checkins_status_check;
alter table public.job_safety_checkins add constraint job_safety_checkins_status_check
  check (status = any (array['scheduled','completed','cancelled','missed']));
alter table public.job_safety_checkins drop constraint if exists job_safety_checkins_stage_check;
alter table public.job_safety_checkins add constraint job_safety_checkins_stage_check
  check (escalation_stage between 0 and 2);
create index if not exists job_safety_checkins_open_idx
  on public.job_safety_checkins (expected_at) where status in ('scheduled','missed');

-- 2. Trusted contacts (in-app users the teen designates; configuration UI does not exist yet)
create table if not exists private.teen_trusted_contacts (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references public.profiles(id),
  contact_user_id uuid not null references public.profiles(id),
  status text not null default 'active' check (status in ('active','revoked')),
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  check (teen_user_id <> contact_user_id),
  unique (teen_user_id, contact_user_id)
);

-- 3. Durable missed-check-in safety events (staff review; not a misconduct report)
create table if not exists private.missed_checkin_events (
  id uuid primary key default gen_random_uuid(),
  checkin_id uuid not null unique references public.job_safety_checkins(id),
  job_id uuid not null,
  teen_user_id uuid not null,
  event_type text not null default 'missed_checkin' check (event_type = 'missed_checkin'),
  missed_at timestamptz not null,
  stage smallint not null default 1,
  safety_status text,
  status text not null default 'open' check (status in ('open','acknowledged','resolved')),
  resolution text,
  staff_queued_at timestamptz,
  reviewed_by uuid,
  review_note text,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table private.missed_checkin_events is
  'Safety event for staff review. Not a misconduct report and never a basis for automatic penalties against the teen.';
create index if not exists missed_checkin_events_status_idx on private.missed_checkin_events (status, missed_at desc);

-- 4. Notification attempt log; its unique key makes every escalation step idempotent
create table if not exists private.missed_checkin_notifications (
  id uuid primary key default gen_random_uuid(),
  checkin_id uuid not null references public.job_safety_checkins(id),
  stage smallint not null,
  recipient_user_id uuid not null,
  recipient_role text not null,
  notification_id uuid,
  result text not null default 'pending',
  attempted_at timestamptz not null default now(),
  unique (checkin_id, stage, recipient_user_id, recipient_role)
);

do $m$
declare t text;
begin
  foreach t in array array['teen_trusted_contacts','missed_checkin_events','missed_checkin_notifications'] loop
    execute format('alter table private.%I enable row level security', t);
    execute format('revoke all on private.%I from public, anon, authenticated', t);
    execute format('create policy mort_private_deny_all on private.%I for all using (false) with check (false)', t);
  end loop;
end $m$;

-- 5. Idempotent notification helper
create or replace function private.mort_checkin_notify(
  p_checkin uuid, p_stage smallint, p_user uuid, p_role text,
  p_type text, p_title text, p_body text, p_data jsonb)
returns boolean
language plpgsql security definer set search_path = ''
as $fn$
declare v_log uuid; v_notif uuid;
begin
  insert into private.missed_checkin_notifications(checkin_id, stage, recipient_user_id, recipient_role, result)
  values (p_checkin, p_stage, p_user, p_role, 'pending')
  on conflict (checkin_id, stage, recipient_user_id, recipient_role) do nothing
  returning id into v_log;
  if v_log is null then return false; end if;
  insert into public.notifications(user_id, notification_type, title, body, data)
  values (p_user, p_type, left(p_title, 120), left(p_body, 1000), p_data)
  returning id into v_notif;
  update private.missed_checkin_notifications
     set notification_id = v_notif, result = 'in_app_created' where id = v_log;
  return true;
end;
$fn$;

-- 6. Resolution when the teen checks in late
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
    select distinct n.recipient_user_id uid, 'resolved_'||n.recipient_role as role
    from private.missed_checkin_notifications n
    where n.checkin_id = p_checkin and n.recipient_role <> 'teen' and n.recipient_role <> 'staff' and n.stage in (1,2)
  loop
    perform private.mort_checkin_notify(p_checkin, 3::smallint, rec.uid, rec.role, 'missed_checkin_resolved',
      'Check-in received', v_name || ' has now completed the safety check-in you were notified about.',
      jsonb_build_object('event','missed_checkin_resolved','checkin_id',p_checkin,'job_id',v_event.job_id));
  end loop;
end;
$fn$;

-- 7. Worker
create or replace function private.escalate_missed_job_checkins_worker()
returns jsonb
language plpgsql security definer set search_path = ''
as $fn$
declare
  r record; rec record;
  v_name text; v_safety text; v_event uuid; v_missed_at timestamptz; v_body text; v_had_trusted boolean;
  n_remind int := 0; n_missed int := 0; n_escalated int := 0; n_errors int := 0;
begin
  if not pg_try_advisory_xact_lock(hashtext('mort_missed_checkin_worker')) then
    return jsonb_build_object('ok', true, 'skipped', 'another_run_in_progress');
  end if;

  -- Stage 0: reminder at expected_at (only while still within the first 5 minutes)
  for r in
    select c.id, c.job_id, c.teen_user_id, j.title
    from public.job_safety_checkins c
    join public.jobs j on j.id = c.job_id
    join public.profiles p on p.id = c.teen_user_id and p.account_status = 'active'
    where c.status = 'scheduled' and c.reminder_sent_at is null
      and c.expected_at <= now() and c.expected_at + interval '5 minutes' > now()
      and exists (select 1 from public.job_assignments a where a.application_id = c.application_id and a.status in ('accepted','in_progress'))
    order by c.expected_at
    for update of c skip locked
  loop
    begin
      if private.mort_checkin_notify(r.id, 0::smallint, r.teen_user_id, 'teen', 'job_checkin_due',
           'Safety check-in due',
           'Your safety check-in for "' || r.title || '" is due. Open MORT and check in now.',
           jsonb_build_object('event','checkin_due','checkin_id',r.id,'job_id',r.job_id)) then
        n_remind := n_remind + 1;
      end if;
      update public.job_safety_checkins set reminder_sent_at = now() where id = r.id;
    exception when others then
      n_errors := n_errors + 1;
      raise warning 'missed-checkin reminder failed for %: %', r.id, sqlerrm;
    end;
  end loop;

  -- Stage 1: 5 minutes overdue -> mark missed, create staff-reviewable event, notify Guardian and trusted contact
  for r in
    select c.id, c.job_id, c.teen_user_id, c.expected_at, j.title
    from public.job_safety_checkins c
    join public.jobs j on j.id = c.job_id
    where c.status = 'scheduled' and c.expected_at + interval '5 minutes' <= now()
      and exists (select 1 from public.job_assignments a where a.application_id = c.application_id and a.status in ('accepted','in_progress'))
    order by c.expected_at
    for update of c skip locked
  loop
    begin
      v_missed_at := now();
      update public.job_safety_checkins
         set status = 'missed', missed_at = v_missed_at, escalation_stage = 1 where id = r.id;
      select case
               when sp.id is null then 'No recent Safety Ping'
               else 'Latest Safety Ping: ' || case sp.status when 'needs_help' then 'needs help' else 'safe' end
                    || ' (' || greatest(extract(epoch from (now() - sp.created_at))::int / 60, 0) || ' min ago)'
             end
        into v_safety
      from (select 1) x
      left join lateral (select s.id, s.status, s.created_at from public.safety_pings s
                         where s.teen_id = r.teen_user_id and s.created_at > now() - interval '24 hours'
                         order by s.created_at desc limit 1) sp on true;
      select coalesce(display_name, 'A teen') into v_name from public.profiles where id = r.teen_user_id;
      insert into private.missed_checkin_events(checkin_id, job_id, teen_user_id, missed_at, stage, safety_status)
      values (r.id, r.job_id, r.teen_user_id, v_missed_at, 1, v_safety)
      on conflict (checkin_id) do nothing;

      for rec in
        with g as (
          select distinct gl.guardian_user_id as uid
          from public.guardian_links gl
          join public.profiles gp on gp.id = gl.guardian_user_id and gp.account_status = 'active'
          left join public.guardian_preferences gpr on gpr.link_id = gl.id
          left join public.notification_preferences np on np.user_id = gl.guardian_user_id
          where gl.teen_user_id = r.teen_user_id and gl.status = 'active'
            and gl.teen_consent_at is not null and gl.guardian_consent_at is not null
            and coalesce(gpr.job_checkin_alerts, true) and coalesce(np.safety_alerts, true)
        ), t as (
          select distinct tc.contact_user_id as uid
          from private.teen_trusted_contacts tc
          join public.profiles tp on tp.id = tc.contact_user_id and tp.account_status = 'active'
          where tc.teen_user_id = r.teen_user_id and tc.status = 'active'
        )
        select coalesce(g.uid, t.uid) as uid,
               case when g.uid is not null and t.uid is not null then 'guardian_and_trusted_contact'
                    when g.uid is not null then 'guardian' else 'trusted_contact' end as role
        from g full join t on g.uid = t.uid
      loop
        perform private.mort_checkin_notify(r.id, 1::smallint, rec.uid, rec.role, 'missed_checkin',
          'Missed safety check-in',
          v_name || ' did not complete a scheduled safety check-in for "' || r.title
            || '". Please contact them directly. If you think they may be in danger, contact local emergency services.',
          jsonb_build_object('event','missed_checkin','stage',1,'checkin_id',r.id,'job_id',r.job_id,'teen_id',r.teen_user_id));
      end loop;
      n_missed := n_missed + 1;
    exception when others then
      n_errors := n_errors + 1;
      raise warning 'missed-checkin stage 1 failed for %: %', r.id, sqlerrm;
    end;
  end loop;

  -- Stage 2: 10 minutes overdue -> trusted contact as primary recipient + staff queue
  for r in
    select c.id, c.job_id, c.teen_user_id, c.missed_at, j.title, e.id as event_id, e.safety_status
    from public.job_safety_checkins c
    join private.missed_checkin_events e on e.checkin_id = c.id and e.status <> 'resolved'
    join public.jobs j on j.id = c.job_id
    where c.status = 'missed' and c.escalation_stage = 1 and c.expected_at + interval '10 minutes' <= now()
    order by c.expected_at
    for update of c skip locked
  loop
    begin
      select coalesce(display_name, 'A teen') into v_name from public.profiles where id = r.teen_user_id;
      v_body := 'ESCALATION: ' || v_name || ' still has not completed a safety check-in for "' || r.title
        || '". Missed at ' || to_char(r.missed_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC. '
        || coalesce(r.safety_status, 'No recent Safety Ping') || '. MORT does not share live location. '
        || 'Please contact them directly. If you believe they are in immediate danger, call your local emergency number.';
      v_had_trusted := false;
      for rec in
        select distinct tc.contact_user_id as uid
        from private.teen_trusted_contacts tc
        join public.profiles tp on tp.id = tc.contact_user_id and tp.account_status = 'active'
        where tc.teen_user_id = r.teen_user_id and tc.status = 'active'
      loop
        v_had_trusted := true;
        perform private.mort_checkin_notify(r.id, 2::smallint, rec.uid, 'trusted_contact_primary', 'missed_checkin',
          'Safety escalation: missed check-in', v_body,
          jsonb_build_object('event','missed_checkin','stage',2,'checkin_id',r.id,'job_id',r.job_id,'teen_id',r.teen_user_id));
      end loop;
      if not v_had_trusted then
        -- no trusted contact configured: escalate to the linked Guardian instead
        for rec in
          select distinct gl.guardian_user_id as uid
          from public.guardian_links gl
          join public.profiles gp on gp.id = gl.guardian_user_id and gp.account_status = 'active'
          where gl.teen_user_id = r.teen_user_id and gl.status = 'active'
            and gl.teen_consent_at is not null and gl.guardian_consent_at is not null
        loop
          perform private.mort_checkin_notify(r.id, 2::smallint, rec.uid, 'guardian_escalation', 'missed_checkin',
            'Safety escalation: missed check-in', v_body,
            jsonb_build_object('event','missed_checkin','stage',2,'checkin_id',r.id,'job_id',r.job_id,'teen_id',r.teen_user_id));
        end loop;
      end if;
      for rec in
        select distinct ur.user_id as uid
        from private.user_roles ur
        join public.profiles sp on sp.id = ur.user_id and sp.account_status = 'active'
        where ur.role in ('admin','moderator')
      loop
        perform private.mort_checkin_notify(r.id, 2::smallint, rec.uid, 'staff', 'staff_missed_checkin',
          'Missed check-in needs safety review',
          'A teen missed a safety check-in for "' || r.title || '" and it is 10+ minutes overdue. Open the safety queue.',
          jsonb_build_object('event','missed_checkin','stage',2,'checkin_id',r.id,'event_id',r.event_id));
      end loop;
      update private.missed_checkin_events set stage = 2, staff_queued_at = now(), updated_at = now() where id = r.event_id;
      update public.job_safety_checkins set escalation_stage = 2 where id = r.id;
      n_escalated := n_escalated + 1;
    exception when others then
      n_errors := n_errors + 1;
      raise warning 'missed-checkin stage 2 failed for %: %', r.id, sqlerrm;
    end;
  end loop;

  return jsonb_build_object('ok', true, 'reminders', n_remind, 'marked_missed', n_missed,
                            'escalated', n_escalated, 'errors', n_errors);
end;
$fn$;

revoke all on function private.mort_checkin_notify(uuid, smallint, uuid, text, text, text, text, jsonb) from public, anon, authenticated;
revoke all on function private.resolve_missed_checkin(uuid, text) from public, anon, authenticated;
revoke all on function private.escalate_missed_job_checkins_worker() from public, anon, authenticated;
