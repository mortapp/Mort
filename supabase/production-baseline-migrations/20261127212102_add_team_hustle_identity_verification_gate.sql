CREATE OR REPLACE FUNCTION public.create_team_hustle_v1(p_title text, p_description text, p_category text, p_pay_type text, p_pay_amount numeric, p_workers_needed integer, p_city text, p_region text, p_location_notes text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_role public.mort_role;
  v_public_enabled boolean;
  v_maintenance boolean;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;

  select p.role into v_role from public.profiles p where p.id = v_user;
  if v_role is distinct from 'adult'::public.mort_role
     and not private.has_staff_role(array['admin']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'adult_required');
  end if;
  if v_role = 'adult'::public.mort_role
     and not private.has_valid_identity_verification(v_user) then
    return jsonb_build_object('ok', false, 'code', 'adult_verification_required');
  end if;

  select public_marketplace_enabled, maintenance_mode into v_public_enabled, v_maintenance
  from public.mort_release_control where is_primary;
  if not coalesce(v_public_enabled, false) or coalesce(v_maintenance, true) then
    return jsonb_build_object('ok', false, 'code', 'marketplace_unavailable');
  end if;

  if p_title is null or length(btrim(p_title)) < 3 or length(btrim(p_title)) > 120 then
    return jsonb_build_object('ok', false, 'code', 'invalid_title');
  end if;
  if p_description is null or length(btrim(p_description)) < 10 or length(btrim(p_description)) > 2000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_description');
  end if;
  if p_pay_type is null or p_pay_type not in ('per_person','total_split') then
    return jsonb_build_object('ok', false, 'code', 'invalid_pay_type');
  end if;
  if p_pay_amount is not null and (p_pay_amount < 1 or p_pay_amount > 10000) then
    return jsonb_build_object('ok', false, 'code', 'invalid_pay_amount');
  end if;
  if p_workers_needed is null or p_workers_needed < 2 or p_workers_needed > 10 then
    return jsonb_build_object('ok', false, 'code', 'invalid_workers_needed');
  end if;
  if p_region is not null and length(btrim(p_region)) <> 2 then
    return jsonb_build_object('ok', false, 'code', 'invalid_region');
  end if;

  if (select count(*) from public.team_hustles th
      where th.poster_id = v_user and th.status = 'open') >= 10 then
    return jsonb_build_object('ok', false, 'code', 'too_many_open_hustles');
  end if;
  if (select count(*) from public.team_hustles th
      where th.poster_id = v_user and th.created_at > now() - interval '24 hours') >= 5 then
    return jsonb_build_object('ok', false, 'code', 'too_many_posts_today');
  end if;

  insert into public.team_hustles (
    poster_id, title, description, category, pay_type, pay_amount,
    workers_needed, city, region, location_notes
  ) values (
    v_user, btrim(p_title), btrim(p_description), nullif(btrim(coalesce(p_category,'')),''),
    p_pay_type, p_pay_amount, p_workers_needed,
    nullif(btrim(coalesce(p_city,'')),''), upper(nullif(btrim(coalesce(p_region,'')),'')),
    nullif(btrim(coalesce(p_location_notes,'')),'')
  );

  insert into public.admin_audit_log (actor_id, action, target_type, target_id, reason, metadata)
  values (v_user, 'team_hustle_created', 'team_hustle', p_title, null,
          jsonb_build_object('workers_needed', p_workers_needed, 'pay_type', p_pay_type));

  return jsonb_build_object('ok', true);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_review_team_hustle_v1(p_hustle_id uuid, p_decision text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_status text;
  v_reviewed_by uuid;
  v_existing_note text;
  v_target_status text;
  v_poster_id uuid;
  v_reason text := nullif(btrim(coalesce(p_reason,'')), '');
begin
  if v_user is null or not private.is_active_user()
     or not private.has_staff_role(array['admin']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'admin_required');
  end if;
  if p_hustle_id is null or p_decision is null
     or p_decision not in ('approve','reject') then
    return jsonb_build_object('ok', false, 'code', 'review_decision_invalid');
  end if;
  if p_decision = 'reject' and (v_reason is null or length(v_reason) < 3) then
    return jsonb_build_object('ok', false, 'code', 'rejection_reason_required');
  end if;
  if v_reason is not null and length(v_reason) > 1000 then
    return jsonb_build_object('ok', false, 'code', 'review_reason_too_long');
  end if;

  select th.review_status, th.reviewed_by, th.review_note, th.poster_id
    into v_status, v_reviewed_by, v_existing_note, v_poster_id
  from public.team_hustles th where th.id = p_hustle_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'team_hustle_not_found');
  end if;
  if v_poster_id = v_user then
    return jsonb_build_object('ok', false, 'code', 'admin_self_review_not_allowed');
  end if;
  if p_decision = 'approve' and not private.has_valid_identity_verification(v_poster_id) then
    return jsonb_build_object('ok', false, 'code', 'poster_identity_verification_required');
  end if;

  v_target_status := case when p_decision = 'approve' then 'approved' else 'rejected' end;
  if v_status <> 'pending' then
    if v_status = v_target_status and v_reviewed_by = v_user
       and v_existing_note is not distinct from v_reason then
      return jsonb_build_object('ok', true, 'review_status', v_status, 'replayed', true);
    end if;
    return jsonb_build_object('ok', false, 'code', 'team_hustle_not_pending_review');
  end if;

  update public.team_hustles
  set review_status = v_target_status,
      reviewed_at = now(),
      reviewed_by = v_user,
      review_note = v_reason
  where id = p_hustle_id and review_status = 'pending';
  if not found then
    return jsonb_build_object('ok', false, 'code', 'team_hustle_not_pending_review');
  end if;

  insert into public.admin_audit_log (actor_id, action, target_type, target_id, reason, metadata)
  values (v_user, 'team_hustle_reviewed', 'team_hustle', p_hustle_id::text, v_reason,
          jsonb_build_object('decision', v_target_status));
  return jsonb_build_object('ok', true, 'review_status', v_target_status, 'replayed', false);
end;
$function$;

CREATE OR REPLACE FUNCTION public.join_team_hustle_v1(p_hustle_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_role public.mort_role;
  v_dob date;
  v_age integer;
  v_hustle public.team_hustles%rowtype;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;

  select p.role, p.date_of_birth into v_role, v_dob
  from public.profiles p where p.id = v_user;
  v_age := case when v_dob is null then null else private.mort_age_years(v_dob) end;
  if v_role <> 'teen' or v_age is null or v_age not between 13 and 17 then
    return jsonb_build_object('ok', false, 'code', 'teen_required');
  end if;

  select * into v_hustle from public.team_hustles th
  where th.id = p_hustle_id
  for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'not_found');
  end if;
  if v_hustle.review_status <> 'approved' then
    return jsonb_build_object('ok', false, 'code', 'staff_review_required');
  end if;
  if not private.has_valid_identity_verification(v_hustle.poster_id) then
    return jsonb_build_object('ok', false, 'code', 'hustle_closed');
  end if;
  if v_hustle.status <> 'open' then
    return jsonb_build_object('ok', false, 'code', 'hustle_closed');
  end if;
  if v_hustle.poster_id = v_user then
    return jsonb_build_object('ok', false, 'code', 'cannot_join_own_hustle');
  end if;
  if v_age < v_hustle.age_min or v_age > v_hustle.age_max then
    return jsonb_build_object('ok', false, 'code', 'age_out_of_range');
  end if;
  if exists (select 1 from public.team_hustle_members m
             where m.hustle_id = p_hustle_id and m.user_id = v_user) then
    return jsonb_build_object('ok', false, 'code', 'already_member');
  end if;
  if (select count(*) from public.team_hustle_members m
      where m.hustle_id = p_hustle_id) >= v_hustle.workers_needed then
    return jsonb_build_object('ok', false, 'code', 'hustle_full');
  end if;
  if (select count(*) from public.team_hustle_members m
      where m.user_id = v_user and m.joined_at > now() - interval '24 hours') >= 20 then
    return jsonb_build_object('ok', false, 'code', 'too_many_joins_today');
  end if;

  insert into public.team_hustle_members (hustle_id, user_id)
  values (p_hustle_id, v_user);
  return jsonb_build_object('ok', true);
end;
$function$;

CREATE OR REPLACE FUNCTION public.list_team_hustles_v1()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not private.is_active_user() then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(row_to_json(h) order by (h.status = 'open') desc, h.created_at desc)
    from (
      select
        th.id, th.title, th.description, th.category, th.city, th.region,
        th.workers_needed, th.age_min, th.age_max, th.pay_amount, th.pay_type,
        case
          when th.poster_id = v_user
            or private.has_staff_role(array['admin','moderator']::public.mort_role[])
          then th.location_notes
          else null
        end as location_notes,
        th.status, th.review_status, th.review_note, th.created_at,
        (select count(*) from public.team_hustle_members m
         where m.hustle_id = th.id)::int as joined_count,
        p.display_name as poster_display_name,
        exists(select 1 from public.team_hustle_members m
               where m.hustle_id = th.id and m.user_id = v_user) as my_membership,
        (th.poster_id = v_user) as i_am_poster
      from public.team_hustles th
      join public.profiles p on p.id = th.poster_id
      where th.created_at > now() - interval '60 days'
        and (
          (th.review_status = 'approved' and private.has_valid_identity_verification(th.poster_id))
          or th.poster_id = v_user
          or private.has_staff_role(array['admin']::public.mort_role[])
        )
      order by (th.status = 'open') desc, th.created_at desc
      limit 50
    ) h
  ), '[]'::jsonb);
end;
$function$;
