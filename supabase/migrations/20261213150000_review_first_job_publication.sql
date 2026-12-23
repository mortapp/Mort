-- Development chain only (supabase/migrations). Production publishes
-- review-first already (save_job_draft_or_publish -> 'under_review'); this
-- brings the dev chain to the same contract.
--
-- 20261031233900 added jobs_check2 (status 'open' requires
-- safety_review_status = 'approved') but the dev chain had no approval path,
-- so every publish violated the constraint. This migration:
--   1. routes any attempt to open an unapproved job to 'pending_review'
--      (BEFORE trigger, named to run after the other BEFORE triggers);
--   2. adds the staff-only public.review_job_safety RPC that approves
--      (-> open, applications open) or rejects/flags a pending job.
-- Existing records are not auto-approved.
begin;

create or replace function private.enforce_review_first_job_open()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.status = 'open'::public.job_status
     and new.safety_review_status is distinct from 'approved' then
    new.status := 'pending_review'::public.job_status;
  end if;
  return new;
end;
$function$;

revoke all on function private.enforce_review_first_job_open() from public, anon, authenticated;

drop trigger if exists jobs_zz_review_first_open on public.jobs;
create trigger jobs_zz_review_first_open
  before insert or update of status, safety_review_status on public.jobs
  for each row execute function private.enforce_review_first_job_open();

create or replace function public.review_job_safety(
  p_job_id uuid,
  p_decision text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_job public.jobs%rowtype;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'code', 'staff_review_required');
  end if;
  if p_decision is null or p_decision not in ('approved', 'rejected', 'flagged') then
    return jsonb_build_object('ok', false, 'code', 'invalid_review_decision');
  end if;
  if p_note is not null and char_length(p_note) > 1000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_review_note');
  end if;

  select * into v_job from public.jobs where id = p_job_id for update;
  if v_job.id is null then
    return jsonb_build_object('ok', false, 'code', 'job_not_found');
  end if;
  if v_job.poster_id = auth.uid() then
    return jsonb_build_object('ok', false, 'code', 'review_conflict_of_interest');
  end if;
  if v_job.status <> 'pending_review'::public.job_status then
    return jsonb_build_object('ok', false, 'code', 'job_not_pending_review',
      'status', v_job.status);
  end if;

  if p_decision = 'approved' then
    update public.jobs
    set safety_review_status = 'approved',
        status = 'open'::public.job_status,
        applications_open = true,
        updated_at = now()
    where id = p_job_id
    returning * into v_job;
  else
    update public.jobs
    set safety_review_status = p_decision,
        applications_open = false,
        updated_at = now()
    where id = p_job_id
    returning * into v_job;
  end if;

  return jsonb_build_object(
    'ok', true,
    'job_id', v_job.id,
    'status', v_job.status,
    'safety_review_status', v_job.safety_review_status
  );
end;
$function$;

revoke all on function public.review_job_safety(uuid, text, text) from public, anon;
grant execute on function public.review_job_safety(uuid, text, text) to authenticated;

comment on function public.review_job_safety(uuid, text, text) is
  'Staff-only job safety review. Approve opens a pending_review job; reject/flag keeps it closed. Posters cannot review their own jobs.';

commit;

-- Break the jobs <-> profiles RLS cycle. jobs_select_visible checked the
-- poster's account status through public.profiles, whose own SELECT policy
-- joins public.jobs, so any non-poster read of an open job raised
-- "infinite recursion detected in policy for relation profiles". The poster
-- status check now runs through a narrow SECURITY DEFINER helper that
-- returns a single boolean and exposes no profile columns.
create or replace function private.profile_is_active(p_profile_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = p_profile_id
      and p.account_status = 'active'
  );
$$;

revoke all on function private.profile_is_active(uuid) from public, anon;
grant execute on function private.profile_is_active(uuid) to authenticated, service_role;

drop policy if exists jobs_select_visible on public.jobs;
create policy jobs_select_visible on public.jobs
  for select to authenticated
  using (
    poster_id = (select auth.uid())
    or private.has_staff_role(array['admin'::public.mort_role, 'moderator'::public.mort_role])
    or (
      status::text = 'open'
      and safety_review_status = 'approved'
      and private.is_active_user()
      and private.profile_is_active(poster_id)
    )
  );

-- Enum-lineage compatibility. Some marketplace functions compare
-- jobs.status against literals cast to public.mort_job_status, but on this
-- chain jobs.status is public.job_status, which raises
-- "operator does not exist: job_status <> mort_job_status". Untyped string
-- literals coerce to whichever enum the column uses, so the casts are
-- removed without changing any comparison value.
do $$
declare
  v_fn record;
  v_def text;
  v_new text;
begin
  for v_fn in
    select p.oid
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'private')
      and p.prosrc like '%::public.mort_job_status%'
      and exists (
        select 1 from pg_attribute a
        where a.attrelid = 'public.jobs'::regclass
          and a.attname = 'status'
          and a.atttypid <> 'public.mort_job_status'::regtype
      )
  loop
    v_def := pg_get_functiondef(v_fn.oid);
    v_new := regexp_replace(v_def, '(''[a-z_]+'')::public\.mort_job_status', '\1', 'g');
    if v_new <> v_def then
      execute v_new;
    end if;
  end loop;
end;
$$;
