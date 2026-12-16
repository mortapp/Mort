-- The production lifecycle creates a job_assignments row when a job
-- application is accepted. The generic replay stores the lifecycle in
-- public.applications, so mirror the authoritative state transitions here.
create or replace function private.sync_assignment_from_application()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_job public.jobs%rowtype;
  v_assignment_status text;
  v_pay_amount numeric;
begin
  if new.status::text not in ('accepted', 'in_progress', 'completed')
     or old.status::text = new.status::text then
    return new;
  end if;

  select * into v_job
  from public.jobs
  where id = new.job_id;
  if not found then
    raise exception 'assignment_job_not_found';
  end if;

  v_assignment_status := new.status::text;
  v_pay_amount := coalesce(
    nullif(to_jsonb(v_job)->>'pay_amount', '')::numeric,
    nullif(to_jsonb(v_job)->>'pay_amount_cents', '')::numeric / 100
  );
  if v_pay_amount is null or v_pay_amount <= 0 then
    raise exception 'assignment_amount_invalid';
  end if;

  insert into public.job_assignments (
    job_id, application_id, teen_user_id, adult_user_id, agreed_amount, status
  ) values (
    new.job_id, new.id, new.teen_id, v_job.poster_id, v_pay_amount,
    v_assignment_status
  )
  on conflict (application_id) do update
    set status = excluded.status
    where public.job_assignments.job_id = excluded.job_id
      and public.job_assignments.teen_user_id = excluded.teen_user_id
      and public.job_assignments.adult_user_id = excluded.adult_user_id
      and public.job_assignments.status in ('accepted', 'in_progress');

  if not found then
    raise exception 'assignment_state_conflict';
  end if;
  return new;
end;
$function$;

revoke all on function private.sync_assignment_from_application()
  from public, anon, authenticated;

drop trigger if exists applications_sync_job_assignment on public.applications;
create trigger applications_sync_job_assignment
after update of status on public.applications
for each row execute function private.sync_assignment_from_application();
