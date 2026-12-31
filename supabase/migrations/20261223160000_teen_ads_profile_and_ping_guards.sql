-- Defensive hardening from the 2026-12-23 security and teen-safety audit.
-- Does not weaken existing RLS, grants, or staff checks.
-- Replay-safe across the generic profiles.dob schema and production
-- profiles.date_of_birth schema.

-- D5 follow-through: guardian_setup_status is owned by guardian RPCs.
-- A client write can assert "linked" without an accepted invitation.
-- Date of birth is an eligibility control and must stay server-owned after
-- the first stored value. Column revokes stop PostgREST; SECURITY DEFINER
-- RPCs continue to write as the function owner.
do $$
begin
  if exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name = 'guardian_setup_status'
  ) then
    execute 'revoke update (guardian_setup_status) on public.profiles from authenticated';
    execute 'revoke update (guardian_setup_status) on public.profiles from anon';
  end if;
  if exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name = 'dob'
  ) then
    execute 'revoke update (dob) on public.profiles from authenticated';
    execute 'revoke update (dob) on public.profiles from anon';
  end if;
  if exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name = 'date_of_birth'
  ) then
    execute 'revoke update (date_of_birth) on public.profiles from authenticated';
    execute 'revoke update (date_of_birth) on public.profiles from anon';
  end if;
end;
$$;

-- Defense in depth if a future table-level UPDATE grant reappears.
-- SECURITY INVOKER so current_user is the PostgREST role for direct writes
-- and the function owner for SECURITY DEFINER RPC writes.
create or replace function public.protect_profile_eligibility_fields()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_internal_update text := current_setting('mort.internal_update', true);
  v_jwt_role text := coalesce(auth.jwt()->>'role', '');
  v_trusted_server boolean :=
    current_user in ('postgres', 'supabase_admin', 'service_role')
    or v_jwt_role = 'service_role';
  v_old_dob date;
  v_new_dob date;
begin
  if v_trusted_server or v_internal_update = 'true' then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    if to_jsonb(old) ? 'dob' then
      v_old_dob := nullif(to_jsonb(old)->>'dob', '')::date;
      v_new_dob := nullif(to_jsonb(new)->>'dob', '')::date;
    elsif to_jsonb(old) ? 'date_of_birth' then
      v_old_dob := nullif(to_jsonb(old)->>'date_of_birth', '')::date;
      v_new_dob := nullif(to_jsonb(new)->>'date_of_birth', '')::date;
    end if;

    if v_old_dob is not null and v_new_dob is distinct from v_old_dob then
      raise exception 'date_of_birth_change_requires_server';
    end if;

    if to_jsonb(old) ? 'guardian_setup_status'
       and (to_jsonb(old)->>'guardian_setup_status')
           is distinct from (to_jsonb(new)->>'guardian_setup_status') then
      raise exception 'guardian_setup_status_requires_server';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists profiles_protect_eligibility_fields on public.profiles;
create trigger profiles_protect_eligibility_fields
before update on public.profiles
for each row execute function public.protect_profile_eligibility_fields();

revoke all on function public.protect_profile_eligibility_fields() from public, anon, authenticated;

-- Safety Ping visibility must be evaluated for the signed-in recipient only.
-- The previous helper accepted an arbitrary recipient UUID and could be used
-- as a guardian-relationship oracle.
do $$
begin
  if to_regprocedure('private.safety_ping_still_visible(uuid,jsonb)') is not null
     and to_regprocedure('private.is_eligible_guardian_of(uuid,uuid)') is not null then
    execute $fn$
      create or replace function private.safety_ping_still_visible(p_recipient uuid, p_data jsonb)
      returns boolean
      language sql
      stable
      security definer
      set search_path to ''
      as $body$
        select (select auth.uid()) is not null
           and p_recipient is not distinct from (select auth.uid())
           and private.try_uuid(p_data->>'teen_id') is not null
           and private.is_eligible_guardian_of((select auth.uid()), private.try_uuid(p_data->>'teen_id'));
      $body$;
    $fn$;
    execute 'revoke all on function private.safety_ping_still_visible(uuid, jsonb) from public, anon';
    execute 'grant execute on function private.safety_ping_still_visible(uuid, jsonb) to authenticated';
  end if;
end;
$$;

-- Documented product rule: no rewarded ads for teens pending legal review.
-- get_ad_eligibility previously ignored p_ad_format when deciding allowed.
do $$
begin
  if to_regprocedure('public.get_ad_eligibility(text,public.ad_format)') is null then
    return;
  end if;
  if to_regclass('public.user_ad_preferences') is null then
    return;
  end if;

  execute $fn$
    create or replace function public.get_ad_eligibility(p_placement text, p_ad_format public.ad_format)
    returns table (
      allowed boolean,
      reason text,
      request_non_personalized boolean
    )
    language plpgsql
    stable
    security definer
    set search_path = ''
    as $body$
    declare
      v_uid uuid := (select auth.uid());
      v_role text;
      v_dob date;
      v_ad_free boolean := false;
      v_consent_ready boolean := false;
      v_personalized boolean := false;
      v_age_restricted boolean := true;
      v_is_minor boolean := true;
      v_sensitive boolean;
    begin
      if v_uid is null then
        return query select false, 'Authentication required.'::text, true;
        return;
      end if;

      select p.role::text,
             case
               when to_jsonb(p) ? 'dob' then nullif(to_jsonb(p)->>'dob', '')::date
               when to_jsonb(p) ? 'date_of_birth' then nullif(to_jsonb(p)->>'date_of_birth', '')::date
               else null
             end
        into v_role, v_dob
      from public.profiles p
      where p.id = v_uid;

      if v_role is null then
        return query select false, 'Authentication required.'::text, true;
        return;
      end if;

      v_is_minor := v_role = 'teen'
        or v_dob is null
        or v_dob > (current_date - interval '18 years');

      if to_regclass('public.user_subscription_status') is not null then
        select coalesce(s.ad_free_active or s.premium_active, false)
          into v_ad_free
        from public.user_subscription_status s
        where s.user_id = v_uid;
        v_ad_free := coalesce(v_ad_free, false);
      end if;

      select prefs.ads_consent_ready, prefs.personalized_ads_allowed, prefs.age_restricted_ads
        into v_consent_ready, v_personalized, v_age_restricted
      from public.user_ad_preferences prefs
      where prefs.user_id = v_uid;

      v_consent_ready := coalesce(v_consent_ready, false);
      v_personalized := coalesce(v_personalized, false);
      v_age_restricted := coalesce(v_age_restricted, true);
      v_sensitive := p_placement = any(array[
        'chat', 'messages', 'safety', 'report', 'proof', 'verification',
        'guardian-approval', 'guardian_approval', 'admin', 'payment', 'paywall',
        'auth', 'onboarding', 'age_gate', 'safety_ping', 'proof_upload',
        'payment_preference', 'dashboard', 'teen_dashboard', 'adult_dashboard',
        'home'
      ]);

      if v_sensitive then
        return query select false, 'Ads disabled on safety-sensitive screens.'::text, true;
        return;
      end if;
      if v_ad_free then
        return query select false, 'Ad-free entitlement active.'::text, true;
        return;
      end if;
      if not v_consent_ready then
        return query select false, 'Consent and ad preferences are not ready.'::text, true;
        return;
      end if;
      if p_ad_format = 'rewarded'::public.ad_format and v_is_minor then
        return query select false, 'Rewarded ads are disabled for teen users until legal review approves placements.'::text, true;
        return;
      end if;

      return query select
        true,
        'Eligible.'::text,
        (v_is_minor or v_age_restricted or not v_personalized);
    end;
    $body$;
  $fn$;

  execute 'revoke execute on function public.get_ad_eligibility(text, public.ad_format) from public, anon';
  execute 'grant execute on function public.get_ad_eligibility(text, public.ad_format) to authenticated, service_role';
end;
$$;

-- Cosmetic Spark grants must not be issued to teen or under-18 accounts.
do $$
begin
  if to_regprocedure('public.grant_mort_spark_reward(uuid)') is null then
    return;
  end if;
  if to_regclass('public.mort_spark_grants') is null then
    return;
  end if;

  execute $fn$
    create or replace function public.grant_mort_spark_reward(
      p_client_request_id uuid
    )
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
    as $body$
    declare
      v_user_id uuid := (select auth.uid());
      v_existing record;
      v_last_granted_at timestamptz;
      v_next_eligible_at timestamptz;
      v_new_id uuid;
      v_new_expires_at timestamptz;
      v_reward_duration constant interval := interval '24 hours';
      v_cooldown constant interval := interval '24 hours';
      v_role text;
      v_dob date;
    begin
      if v_user_id is null then
        return jsonb_build_object('ok', false, 'code', 'authentication_required');
      end if;
      if p_client_request_id is null then
        return jsonb_build_object('ok', false, 'code', 'client_request_id_required');
      end if;

      select p.role::text,
             case
               when to_jsonb(p) ? 'dob' then nullif(to_jsonb(p)->>'dob', '')::date
               when to_jsonb(p) ? 'date_of_birth' then nullif(to_jsonb(p)->>'date_of_birth', '')::date
               else null
             end
        into v_role, v_dob
      from public.profiles p
      where p.id = v_user_id;

      if v_role is null
         or v_role = 'teen'
         or v_dob is null
         or v_dob > (current_date - interval '18 years') then
        return jsonb_build_object('ok', false, 'code', 'rewarded_ads_disabled_for_teens');
      end if;

      select id, expires_at
      into v_existing
      from public.mort_spark_grants
      where user_id = v_user_id
        and client_request_id = p_client_request_id;

      if found then
        return jsonb_build_object(
          'ok', true,
          'grant_id', v_existing.id,
          'expires_at', v_existing.expires_at,
          'replayed', true
        );
      end if;

      if not public.check_rate_limit('mort_spark_reward', 5, 3600) then
        return jsonb_build_object('ok', false, 'code', 'rate_limited');
      end if;

      select granted_at
        into v_last_granted_at
      from public.mort_spark_grants
      where user_id = v_user_id
      order by granted_at desc
      limit 1;

      if v_last_granted_at is not null and v_last_granted_at > now() - v_cooldown then
        v_next_eligible_at := v_last_granted_at + v_cooldown;
        return jsonb_build_object(
          'ok', false,
          'code', 'cooldown_active',
          'next_eligible_at', v_next_eligible_at
        );
      end if;

      perform public.record_rate_limit_event('mort_spark_reward', null);

      insert into public.mort_spark_grants (
        user_id,
        client_request_id,
        granted_at,
        expires_at
      ) values (
        v_user_id,
        p_client_request_id,
        now(),
        now() + v_reward_duration
      )
      on conflict (user_id, client_request_id) do nothing
      returning id, expires_at into v_new_id, v_new_expires_at;

      if v_new_id is null then
        select id, expires_at
        into v_new_id, v_new_expires_at
        from public.mort_spark_grants
        where user_id = v_user_id
          and client_request_id = p_client_request_id;
      end if;

      return jsonb_build_object(
        'ok', true,
        'grant_id', v_new_id,
        'expires_at', v_new_expires_at,
        'replayed', false
      );
    end;
    $body$;
  $fn$;

  execute 'revoke all on function public.grant_mort_spark_reward(uuid) from public, anon';
  execute 'grant execute on function public.grant_mort_spark_reward(uuid) to authenticated';
end;
$$;
