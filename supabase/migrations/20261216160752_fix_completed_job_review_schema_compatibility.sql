-- The production-baseline chain already defines this participant-scoped RPC.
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
  -- reviews in the production schema carry application_id, while the clean
  -- replay schema keys reviews by job_id and reviewer_id. The assignment
  -- lookup above already binds this call to the exact application; use the
  -- portable job/reviewer key for the review row itself.
  where job_id = v_assignment.job_id and reviewer_id = v_user;
  if found then
    if v_existing.rating = p_rating then
      return jsonb_build_object('ok', true, 'id', v_existing.id, 'replayed', true);
    end if;
    return jsonb_build_object('ok', false, 'code', 'already_reviewed');
  end if;

  insert into public.reviews (job_id, reviewer_id, subject_id, rating)
  values (v_assignment.job_id, v_user, v_subject, p_rating)
  returning id into v_new_id;

  return jsonb_build_object('ok', true, 'id', v_new_id, 'replayed', false);
end;
$function$;

revoke all on function public.submit_review_v1(uuid, integer)
  from public, anon;
grant execute on function public.submit_review_v1(uuid, integer)
  to authenticated;

notify pgrst, 'reload schema';
