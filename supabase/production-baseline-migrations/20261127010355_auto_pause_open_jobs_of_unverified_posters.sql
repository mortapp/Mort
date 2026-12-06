create or replace function private.pause_jobs_of_unverified_posters_v1()
returns integer
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_paused integer := 0;
  v_row record;
begin
  for v_row in
    select j.id, j.poster_id
    from public.jobs j
    where j.status = 'open'::public.mort_job_status
      and not private.has_valid_identity_verification(j.poster_id)
    for update of j skip locked
  loop
    perform set_config('mort.job_action', 'auto_pause_identity_verification', true);
    update public.jobs
       set status = 'paused'::public.mort_job_status, applications_open = false
     where id = v_row.id;
    insert into public.notifications(user_id, notification_type, title, body, data)
    values (v_row.poster_id, 'job_update', 'Job paused',
            'Your job was paused because your identity verification is missing or expired. Complete verification to resume it.',
            jsonb_build_object('job_id', v_row.id));
    v_paused := v_paused + 1;
  end loop;
  return v_paused;
end;
$fn$;

revoke all on function private.pause_jobs_of_unverified_posters_v1() from public, anon, authenticated;

select cron.schedule(
  'pause-unverified-poster-jobs-every-15-min',
  '*/15 * * * *',
  $c$select private.pause_jobs_of_unverified_posters_v1();$c$
);
