-- The production baseline carries reviews.application_id; the clean generic
-- chain historically did not. Restore that relationship in the generic chain
-- without changing the production shape or weakening review authorization.
alter table public.reviews
  add column if not exists application_id uuid;

do $column_comment$
begin
  if not exists (
    select 1
    from pg_attribute attribute_row
    where attribute_row.attrelid = 'public.reviews'::regclass
      and attribute_row.attname = 'application_id'
      and not attribute_row.attisdropped
  ) then
    raise exception 'reviews_application_id_missing_after_compatibility_add';
  end if;
end;
$column_comment$;

do $constraint$
begin
  if not exists (
    select 1
    from pg_constraint constraint_row
    join unnest(constraint_row.conkey) key_column(attnum) on true
    join pg_attribute attribute_row
      on attribute_row.attrelid = constraint_row.conrelid
     and attribute_row.attnum = key_column.attnum
    where constraint_row.conrelid = 'public.reviews'::regclass
      and constraint_row.contype = 'f'
      and attribute_row.attname = 'application_id'
  ) then
    alter table public.reviews
      add constraint reviews_application_id_job_assignment_fkey
      foreign key (application_id)
      references public.job_assignments(application_id)
      on delete restrict;
  end if;
end;
$constraint$;

create unique index if not exists reviews_one_per_side_per_application
  on public.reviews(application_id, reviewer_id)
  where application_id is not null;

-- The production baseline already has a stronger participant policy with
-- bilateral completion timestamps. Rebuild only the generic-chain policy,
-- where the application relation is public.applications.
do $policy$
declare
  v_application_relation regclass;
begin
  if to_regclass('public.job_applications') is not null
     and exists (
       select 1 from pg_class relation
       where relation.oid = to_regclass('public.job_applications')
         and relation.relkind in ('r', 'p')
     ) then
    -- Leave the production policy intact; it also checks both completion
    -- confirmation timestamps and was reviewed against the physical schema.
    return;
  elsif to_regclass('public.applications') is not null then
    v_application_relation := 'public.applications'::regclass;
  else
    raise exception 'review_application_relation_missing';
  end if;

  -- Bind direct review inserts to a completed assignment and participant
  -- pair in the generic chain as defense in depth for authenticated INSERT.
  drop policy if exists reviews_insert_participant on public.reviews;
  execute format($create_policy$
    create policy reviews_insert_participant
    on public.reviews for insert to authenticated
    with check (
      reviewer_id = (select auth.uid())
      and exists (
        select 1
        from public.job_assignments assignment
        join public.jobs job on job.id = assignment.job_id
        join %s application
          on application.id = assignment.application_id
         and application.job_id = assignment.job_id
        where assignment.application_id = reviews.application_id
          and assignment.job_id = reviews.job_id
          and assignment.status = 'completed'
          and job.status::text = 'completed'
          and application.status::text = 'completed'
          and (
            (assignment.teen_user_id = reviews.reviewer_id
              and assignment.adult_user_id = reviews.subject_id)
            or (assignment.adult_user_id = reviews.reviewer_id
              and assignment.teen_user_id = reviews.subject_id)
          )
      )
    )
  $create_policy$, v_application_relation);
end;
$policy$;

-- Keep clean generic replays aligned with the shipped contract.
create or replace function public.submit_review_v1(
  p_application_id uuid,
  p_rating integer
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user uuid := auth.uid();
  v_assignment public.job_assignments%rowtype;
  v_subject uuid;
  v_existing public.reviews%rowtype;
  v_new_id uuid;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    return jsonb_build_object('ok', false, 'code', 'invalid_rating');
  end if;

  select * into v_assignment
  from public.job_assignments
  where application_id = p_application_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'assignment_not_found');
  end if;
  if v_assignment.teen_user_id <> v_user
     and v_assignment.adult_user_id <> v_user then
    return jsonb_build_object('ok', false, 'code', 'not_a_participant');
  end if;
  if v_assignment.status <> 'completed' then
    return jsonb_build_object('ok', false, 'code', 'job_not_completed');
  end if;
  v_subject := case
    when v_assignment.teen_user_id = v_user then v_assignment.adult_user_id
    else v_assignment.teen_user_id
  end;

  select * into v_existing
  from public.reviews
  where application_id = p_application_id and reviewer_id = v_user;
  if found then
    if v_existing.rating = p_rating then
      return jsonb_build_object('ok', true, 'id', v_existing.id, 'replayed', true);
    end if;
    return jsonb_build_object('ok', false, 'code', 'already_reviewed');
  end if;

  insert into public.reviews (application_id, job_id, reviewer_id, subject_id, rating)
  values (p_application_id, v_assignment.job_id, v_user, v_subject, p_rating)
  returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id, 'replayed', false);
end;
$function$;

revoke all on function public.submit_review_v1(uuid, integer)
  from public, anon;
grant execute on function public.submit_review_v1(uuid, integer)
  to authenticated;

notify pgrst, 'reload schema';
