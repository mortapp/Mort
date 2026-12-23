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
  v_public_enabled boolean;
  v_maintenance boolean;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if not private.is_active_user() then
    return jsonb_build_object('ok', false, 'code', 'active_account_required');
  end if;

  select public_marketplace_enabled, maintenance_mode into v_public_enabled, v_maintenance
  from public.mort_release_control where is_primary;
  if not coalesce(v_public_enabled, false) or coalesce(v_maintenance, true) then
    return jsonb_build_object('ok', false, 'code', 'marketplace_unavailable');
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
  v_public_enabled boolean;
  v_maintenance boolean;
  v_marketplace_open boolean;
begin
  if v_user is null or not private.is_active_user() then
    return '[]'::jsonb;
  end if;

  select public_marketplace_enabled, maintenance_mode into v_public_enabled, v_maintenance
  from public.mort_release_control where is_primary;
  v_marketplace_open := coalesce(v_public_enabled, false) and not coalesce(v_maintenance, true);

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
          (th.review_status = 'approved' and private.has_valid_identity_verification(th.poster_id) and v_marketplace_open)
          or th.poster_id = v_user
          or private.has_staff_role(array['admin']::public.mort_role[])
        )
      order by (th.status = 'open') desc, th.created_at desc
      limit 50
    ) h
  ), '[]'::jsonb);
end;
$function$;
