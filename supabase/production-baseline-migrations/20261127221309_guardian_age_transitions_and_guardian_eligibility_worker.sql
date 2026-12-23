create or replace function private.audit_guardian_link_revocation()
returns trigger
language plpgsql security definer set search_path = ''
as $function$
begin
  if new.status = 'revoked' and old.status is distinct from new.status then
    if coalesce(current_setting('mort.system_revocation', true), '') = 'on' then
      new.revoked_at := coalesce(new.revoked_at, now());   -- revoked_by stays null = system action
    else
      new.revoked_by := coalesce(new.revoked_by, auth.uid(), new.initiated_by);
      new.revoked_at := coalesce(new.revoked_at, now());
    end if;
  end if;
  return new;
end;
$function$;

create table if not exists private.guardian_reconsent_required (
  teen_user_id uuid primary key references public.profiles(id),
  reason text not null,
  created_at timestamptz not null default now(),
  cleared_at timestamptz
);
alter table private.guardian_reconsent_required enable row level security;
revoke all on private.guardian_reconsent_required from public, anon, authenticated;
create policy mort_private_deny_all on private.guardian_reconsent_required for all using (false) with check (false);

create or replace function private.teen_blocked_pending_guardian(p_teen uuid)
returns boolean
language sql stable security definer set search_path = ''
as $fn$
  select exists (select 1 from private.guardian_reconsent_required r where r.teen_user_id = p_teen and r.cleared_at is null)
     and not exists (
       select 1
       from public.guardian_links gl
       join public.profiles gp on gp.id = gl.guardian_user_id
       join auth.users au on au.id = gl.guardian_user_id
       where gl.teen_user_id = p_teen and gl.status = 'active'
         and gl.teen_consent_at is not null and gl.guardian_consent_at is not null
         and gp.role = 'guardian'::public.mort_role and gp.account_status = 'active'
         and gp.date_of_birth is not null
         and extract(year from age(current_date, gp.date_of_birth)) >= 18
         and au.email_confirmed_at is not null);
$fn$;
revoke all on function private.teen_blocked_pending_guardian(uuid) from public, anon, authenticated;

do $m$
declare v_def text; a1 constant text := 'if private.is_guardian_paused(v_user_id) then';
  b1 constant text := 'if not found then raise exception ''Application not found''; end if;';
begin
  v_def := pg_get_functiondef('public.mort_submit_job_application(uuid,text)'::regprocedure);
  if (length(v_def) - length(replace(v_def, a1, ''))) <> length(a1) then raise exception 'submit anchor'; end if;
  execute replace(v_def, a1,
    'if private.teen_blocked_pending_guardian(v_user_id) then raise exception ''An eligible Guardian must complete consent again before you can apply to jobs.''; end if;
  ' || a1);
  v_def := pg_get_functiondef('public.mort_accept_job_application(uuid)'::regprocedure);
  if (length(v_def) - length(replace(v_def, b1, ''))) <> length(b1) then raise exception 'accept anchor'; end if;
  execute replace(v_def, b1, b1 || '
  if private.teen_blocked_pending_guardian(v_app.applicant_id) then raise exception ''guardian_reconsent_required''; end if;');
end $m$;

create or replace function private.apply_guardian_age_transitions()
returns jsonb
language plpgsql security definer set search_path = ''
as $fn$
declare
  rec record; g record; v_jobs jsonb; v_staff record;
  n_adult int := 0; n_links int := 0; n_flagged int := 0; n_under13 int := 0; n_errors int := 0;
begin
  if not pg_try_advisory_xact_lock(hashtext('mort_guardian_age_worker')) then
    return jsonb_build_object('ok', true, 'skipped', 'another_run_in_progress');
  end if;
  perform set_config('mort.system_revocation', 'on', true);

  for rec in
    select p.id from public.profiles p
    where p.role = 'teen'::public.mort_role and p.date_of_birth is not null
      and p.date_of_birth <= (current_date - interval '18 years')::date
    for update of p skip locked
  loop
    begin
      select coalesce(jsonb_agg(a.job_id), '[]'::jsonb) into v_jobs
      from public.job_assignments a where a.teen_user_id = rec.id and a.status in ('accepted','in_progress');
      for g in select gl.id, gl.guardian_user_id from public.guardian_links gl
               where gl.teen_user_id = rec.id and gl.status = 'active' and gl.guardian_user_id is not null loop
        insert into public.notifications(user_id, notification_type, title, body, data)
        values (g.guardian_user_id, 'guardian_link_ended', 'Guardian link ended',
                'A linked teen has turned 18, so your Guardian link has ended and your access to their account has been removed.',
                jsonb_build_object('event','age_transition_18','link_id',g.id));
      end loop;
      update public.guardian_links set status = 'revoked', revoked_at = now(), updated_at = now()
       where teen_user_id = rec.id and status in ('active','pending');
      update public.profiles
         set role = 'pending'::public.mort_role, account_status = 'pending', onboarding_completed_at = null,
             guardian_setup_status = 'not_started', verification_status = 'not_started', updated_at = now()
       where id = rec.id;
      update private.guardian_reconsent_required set cleared_at = now() where teen_user_id = rec.id and cleared_at is null;
      insert into public.notifications(user_id, notification_type, title, body, data)
      values (rec.id, 'age_transition', 'You''ve turned 18: finish adult setup',
              'Your teen account has ended. To use MORT as an adult, complete adult onboarding, accept the adult Terms and finish identity verification. Your Guardian link has ended.',
              jsonb_build_object('event','age_transition_18'));
      insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
      values (null, 'age_transition_18', 'profile', rec.id::text, 'Teen reached 18; guardian link ended, adult onboarding required',
              jsonb_build_object('active_job_ids', v_jobs));
      if jsonb_array_length(v_jobs) > 0 then
        n_flagged := n_flagged + 1;
        for v_staff in select distinct ur.user_id from private.user_roles ur join public.profiles sp on sp.id = ur.user_id and sp.account_status = 'active' where ur.role in ('admin','moderator') loop
          insert into public.notifications(user_id, notification_type, title, body, data)
          values (v_staff.user_id, 'staff_safety_review', 'Age transition on an active job',
                  'A teen turned 18 while assigned to an active job. Review the job for safety. No job was cancelled automatically.',
                  jsonb_build_object('event','age_transition_18','profile_id',rec.id,'job_ids',v_jobs));
        end loop;
      end if;
      n_adult := n_adult + 1;
    exception when others then
      n_errors := n_errors + 1; raise warning 'age transition failed for %: %', rec.id, sqlerrm;
    end;
  end loop;

  for rec in
    select gl.id as link_id, gl.teen_user_id, gl.guardian_user_id,
           case when gp.id is null or au.id is null then 'guardian_account_unavailable'
                when gp.account_status <> 'active' then 'guardian_not_active'
                when gp.role <> 'guardian'::public.mort_role then 'guardian_role_changed'
                when gp.date_of_birth is null or extract(year from age(current_date, gp.date_of_birth)) < 18 then 'guardian_under_18_or_unknown_age'
                else 'guardian_email_unverified' end as reason
    from public.guardian_links gl
    left join public.profiles gp on gp.id = gl.guardian_user_id
    left join auth.users au on au.id = gl.guardian_user_id
    join public.profiles tp on tp.id = gl.teen_user_id and tp.role = 'teen'::public.mort_role
    where gl.status = 'active'
      and (gp.id is null or au.id is null or gp.account_status <> 'active' or gp.role <> 'guardian'::public.mort_role
           or gp.date_of_birth is null or extract(year from age(current_date, gp.date_of_birth)) < 18
           or au.email_confirmed_at is null)
    for update of gl skip locked
  loop
    begin
      update public.guardian_links set status = 'revoked', revoked_at = now(), updated_at = now() where id = rec.link_id;
      update public.profiles set guardian_setup_status = 'not_started', updated_at = now()
       where id = rec.teen_user_id
         and not exists (select 1 from public.guardian_links x where x.teen_user_id = rec.teen_user_id and x.status = 'active');
      insert into private.guardian_reconsent_required(teen_user_id, reason) values (rec.teen_user_id, rec.reason)
      on conflict (teen_user_id) do update set reason = excluded.reason, created_at = now(), cleared_at = null;
      insert into public.notifications(user_id, notification_type, title, body, data)
      values (rec.teen_user_id, 'guardian_link_ended', 'Guardian link ended',
              'Your Guardian link has ended because the Guardian no longer meets MORT requirements. You cannot apply for or accept new jobs until an eligible Guardian completes consent again.',
              jsonb_build_object('event','guardian_ineligible','link_id',rec.link_id));
      if rec.guardian_user_id is not null and exists (select 1 from public.profiles where id = rec.guardian_user_id) then
        insert into public.notifications(user_id, notification_type, title, body, data)
        values (rec.guardian_user_id, 'guardian_link_ended', 'Guardian link ended',
                'Your Guardian link has ended because your account no longer meets MORT Guardian requirements.',
                jsonb_build_object('event','guardian_ineligible','link_id',rec.link_id));
      end if;
      select coalesce(jsonb_agg(a.job_id), '[]'::jsonb) into v_jobs
      from public.job_assignments a where a.teen_user_id = rec.teen_user_id and a.status in ('accepted','in_progress');
      insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
      values (null, 'guardian_link_deactivated', 'guardian_link', rec.link_id::text, rec.reason,
              jsonb_build_object('teen_id', rec.teen_user_id, 'active_job_ids', v_jobs));
      if jsonb_array_length(v_jobs) > 0 then
        n_flagged := n_flagged + 1;
        for v_staff in select distinct ur.user_id from private.user_roles ur join public.profiles sp on sp.id = ur.user_id and sp.account_status = 'active' where ur.role in ('admin','moderator') loop
          insert into public.notifications(user_id, notification_type, title, body, data)
          values (v_staff.user_id, 'staff_safety_review', 'Guardian link ended on an active job',
                  'A teen''s Guardian link was deactivated while they have an active job. Review for safety. No job was cancelled automatically.',
                  jsonb_build_object('event','guardian_ineligible','teen_id',rec.teen_user_id,'job_ids',v_jobs));
        end loop;
      end if;
      n_links := n_links + 1;
    exception when others then
      n_errors := n_errors + 1; raise warning 'guardian eligibility failed for link %: %', rec.link_id, sqlerrm;
    end;
  end loop;

  select count(*) into n_under13 from public.profiles p
   where p.role = 'teen'::public.mort_role and p.date_of_birth is not null and p.date_of_birth > (current_date - interval '13 years')::date;
  if n_under13 > 0 then
    insert into public.admin_audit_log(actor_id, action, target_type, target_id, reason, metadata)
    select null, 'under_13_teen_account_detected', 'profile', p.id::text, 'Teen profile below minimum age 13; requires staff and legal review', '{}'::jsonb
    from public.profiles p
    where p.role = 'teen'::public.mort_role and p.date_of_birth > (current_date - interval '13 years')::date
      and not exists (select 1 from public.admin_audit_log a where a.action = 'under_13_teen_account_detected' and a.target_id = p.id::text);
  end if;

  return jsonb_build_object('ok', true, 'teens_turned_18', n_adult, 'guardian_links_deactivated', n_links,
                            'active_jobs_flagged', n_flagged, 'under_13_detected', n_under13, 'errors', n_errors);
end;
$fn$;
revoke all on function private.apply_guardian_age_transitions() from public, anon, authenticated;
