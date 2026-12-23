-- Production client-contract compatibility for the Flutter app.
-- Pending explicit production approval. Do not apply from this branch.
-- Forward-only. Does not drop objects, disable RLS, or change the 13-17 age range.
--
-- Cause of the client/backend gap: Flutter was built against the generic
-- supabase/migrations chain. Production uses a different catalog
-- (user_blocks, unblock_user_v2, date_of_birth, no update_my_profile).

-- Keep the production unblock_user_v2 contract and restore the generic
-- unblock_user name as a compatibility wrapper. The wrapper returns the
-- generic `removed` flag so older clients still observe a successful unblock.
create or replace function public.unblock_user(p_blocked_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_result jsonb;
  v_removed boolean := false;
begin
  if v_user_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_blocked_id is null or p_blocked_id = v_user_id then
    return jsonb_build_object('ok', false, 'code', 'invalid_block_target');
  end if;

  if to_regprocedure('public.unblock_user_v2(uuid)') is not null then
    v_result := public.unblock_user_v2(p_blocked_id);
    if coalesce((v_result->>'ok')::boolean, false) then
      v_removed := not exists (
        select 1
        from public.user_blocks
        where blocker_id = v_user_id
          and blocked_id = p_blocked_id
      );
      return v_result || jsonb_build_object('removed', v_removed);
    end if;
    return v_result;
  end if;

  delete from public.user_blocks
  where blocker_id = v_user_id
    and blocked_id = p_blocked_id;
  get diagnostics v_removed = row_count;
  return jsonb_build_object('ok', true, 'removed', v_removed, 'blocked_id', p_blocked_id);
end;
$$;

revoke all on function public.unblock_user(uuid) from public, anon;
grant execute on function public.unblock_user(uuid) to authenticated, service_role;

-- Production profiles do not have goals or payment_preference. This RPC
-- updates only public-safe columns that exist on the recovered production
-- catalog and refuses eligibility fields.
create or replace function public.update_my_profile(
  p_patch jsonb,
  p_expected_updated_at timestamptz default null,
  p_client_request_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_result public.profiles%rowtype;
  v_unknown text[];
  v_fields text[];
  v_name text;
  v_bio text;
  v_availability text;
  v_categories text[];
  v_area text;
  v_avatar_path text;
begin
  if v_user_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' then
    return jsonb_build_object('ok', false, 'code', 'profile_patch_required');
  end if;

  select coalesce(array_agg(key order by key), array[]::text[]) into v_fields
  from jsonb_object_keys(p_patch) key;
  if cardinality(v_fields) = 0 then
    return jsonb_build_object('ok', false, 'code', 'profile_patch_empty');
  end if;

  select coalesce(array_agg(key order by key), array[]::text[]) into v_unknown
  from unnest(v_fields) key
  where key not in (
    'display_name', 'bio', 'availability', 'preferred_job_categories',
    'approximate_area', 'avatar_path'
  );
  if cardinality(v_unknown) > 0 then
    return jsonb_build_object(
      'ok', false, 'code', 'protected_or_unknown_profile_field',
      'fields', to_jsonb(v_unknown)
    );
  end if;

  select * into v_profile
  from public.profiles profile
  where profile.id = v_user_id
  for update;
  if v_profile.id is null then
    return jsonb_build_object('ok', false, 'code', 'profile_not_found');
  end if;
  if v_profile.account_status is distinct from 'active' then
    return jsonb_build_object('ok', false, 'code', 'account_not_active');
  end if;
  if p_expected_updated_at is not null
     and abs(extract(epoch from (v_profile.updated_at - p_expected_updated_at))) > 0.001 then
    return jsonb_build_object(
      'ok', false, 'code', 'profile_conflict_detected',
      'current_updated_at', v_profile.updated_at
    );
  end if;

  v_name := case when p_patch ? 'display_name'
    then nullif(btrim(p_patch->>'display_name'), '') else v_profile.display_name end;
  v_bio := case when p_patch ? 'bio'
    then nullif(btrim(p_patch->>'bio'), '') else v_profile.bio end;
  v_availability := case when p_patch ? 'availability'
    then nullif(btrim(p_patch->>'availability'), '') else v_profile.availability end;
  v_area := case when p_patch ? 'approximate_area'
    then nullif(btrim(p_patch->>'approximate_area'), '') else v_profile.approximate_area end;
  v_avatar_path := case when p_patch ? 'avatar_path'
    then nullif(btrim(p_patch->>'avatar_path'), '') else v_profile.avatar_path end;

  if v_name is null or char_length(v_name) not between 1 and 80 or v_name ~ '[[:cntrl:]]' then
    return jsonb_build_object('ok', false, 'code', 'display_name_invalid');
  end if;
  if v_bio is not null and char_length(v_bio) > 500 then
    return jsonb_build_object('ok', false, 'code', 'bio_invalid');
  end if;
  if v_availability is not null and char_length(v_availability) > 240 then
    return jsonb_build_object('ok', false, 'code', 'availability_invalid');
  end if;
  if v_area is not null and char_length(v_area) > 120 then
    return jsonb_build_object('ok', false, 'code', 'approximate_area_invalid');
  end if;
  if v_avatar_path is not null and (
    v_avatar_path not like v_user_id::text || '/%'
    or v_avatar_path !~* '\.jpg$'
    or char_length(v_avatar_path) > 160
  ) then
    return jsonb_build_object('ok', false, 'code', 'avatar_path_invalid');
  end if;

  if p_patch ? 'preferred_job_categories' then
    if jsonb_typeof(p_patch->'preferred_job_categories') <> 'array'
       or jsonb_array_length(p_patch->'preferred_job_categories') > 12
       or exists (
         select 1 from jsonb_array_elements(p_patch->'preferred_job_categories') item
         where jsonb_typeof(item) <> 'string'
            or char_length(btrim(item #>> '{}')) not between 2 and 50
       ) then
      return jsonb_build_object('ok', false, 'code', 'preferred_job_categories_invalid');
    end if;
    select coalesce(array_agg(value order by value), array[]::text[]) into v_categories
    from (
      select distinct lower(btrim(item #>> '{}')) value
      from jsonb_array_elements(p_patch->'preferred_job_categories') item
    ) normalized;
  else
    v_categories := v_profile.preferred_job_categories;
  end if;

  update public.profiles
  set display_name = v_name,
      bio = v_bio,
      availability = v_availability,
      preferred_job_categories = v_categories,
      approximate_area = v_area,
      avatar_path = v_avatar_path,
      avatar_moderation_status = case
        when p_patch ? 'avatar_path' and v_avatar_path is null then 'removed'
        when p_patch ? 'avatar_path' then 'active'
        else avatar_moderation_status
      end,
      avatar_updated_at = case when p_patch ? 'avatar_path' then now() else avatar_updated_at end,
      updated_at = now()
  where id = v_user_id
  returning * into v_result;

  return jsonb_build_object(
    'ok', true,
    'replayed', false,
    'client_request_id', p_client_request_id,
    'profile', to_jsonb(v_result)
  );
end;
$$;

revoke all on function public.update_my_profile(jsonb, timestamptz, uuid) from public, anon;
grant execute on function public.update_my_profile(jsonb, timestamptz, uuid) to authenticated, service_role;
