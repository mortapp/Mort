-- Fail closed on personalized advertising and keep generic onboarding able to
-- write a first date of birth through the server RPC.
-- Does not enable ads. Does not change ages 13-17.

do $$
begin
  if to_regprocedure('public.get_ad_eligibility(text,public.ad_format)') is null then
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
      v_age_restricted boolean := true;
      v_is_minor boolean := true;
      v_sensitive boolean;
    begin
      if v_uid is null then
        return query select false, 'Authentication required.'::text, true;
        return;
      end if;

      select p.role::text,
             coalesce(
               nullif(to_jsonb(p)->>'date_of_birth', '')::date,
               nullif(to_jsonb(p)->>'dob', '')::date
             )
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

      if to_regclass('public.user_ad_preferences') is not null then
        select prefs.ads_consent_ready, prefs.age_restricted_ads
          into v_consent_ready, v_age_restricted
        from public.user_ad_preferences prefs
        where prefs.user_id = v_uid;
      end if;

      v_consent_ready := coalesce(v_consent_ready, false);
      v_age_restricted := coalesce(v_age_restricted, true);
      v_sensitive := p_placement = any(array[
        'chat', 'messages', 'safety', 'report', 'proof', 'verification',
        'guardian-approval', 'guardian_approval', 'admin', 'payment', 'paywall',
        'auth', 'onboarding', 'age_gate', 'safety_ping', 'proof_upload',
        'payment_preference'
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

      -- Client preference toggles are not consent-SDK evidence.
      return query select true, 'Eligible.'::text, true;
    end;
    $body$;
  $fn$;

  execute 'revoke execute on function public.get_ad_eligibility(text, public.ad_format) from public, anon';
  execute 'grant execute on function public.get_ad_eligibility(text, public.ad_format) to authenticated, service_role';
end;
$$;

-- Client preference rows may still be saved. Eligibility ignores
-- personalized_ads_allowed and always requests non-personalized ads.

-- Generic profiles store completion on onboarding_completed. The later
-- onboarding RPC reads onboarding_completed_at and otherwise cannot save DOB.
do $$
declare
  def text;
begin
  if to_regprocedure('public.save_my_onboarding_account_v2(jsonb,uuid,integer)') is null then
    return;
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles'
      and column_name = 'onboarding_completed_at'
  ) then
    return;
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles'
      and column_name = 'onboarding_completed'
  ) then
    return;
  end if;

  def := pg_get_functiondef('public.save_my_onboarding_account_v2(jsonb,uuid,integer)'::regprocedure);
  def := replace(def, 'profile.onboarding_completed_at is not null', 'profile.onboarding_completed is true');
  def := replace(def, 'coalesce(date_of_birth, dob)', 'coalesce(date_of_birth, (p_payload->>''dob'')::date)');
  execute def;
end;
$$;

-- Even when onboarding_completed_at exists, a generic profiles.dob column
-- makes the unqualified dob reference ambiguous and blocks the first DOB save.
do $$
declare
  def text;
begin
  if to_regprocedure('public.save_my_onboarding_account_v2(jsonb,uuid,integer)') is null then
    return;
  end if;
  def := pg_get_functiondef('public.save_my_onboarding_account_v2(jsonb,uuid,integer)'::regprocedure);
  if position('coalesce(date_of_birth, dob)' in def) = 0 then
    return;
  end if;
  def := replace(def, 'coalesce(date_of_birth, dob)', 'coalesce(date_of_birth, (p_payload->>''dob'')::date)');
  execute def;
end;
$$;

-- Generic profiles store the state code in profiles.state, not profiles.region.
do $$
declare
  def text;
begin
  if to_regprocedure('public.save_my_onboarding_account_v2(jsonb,uuid,integer)') is null then
    return;
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles' and column_name = 'region'
  ) then
    return;
  end if;
  def := pg_get_functiondef('public.save_my_onboarding_account_v2(jsonb,uuid,integer)'::regprocedure);
  def := replace(def, 'region = region_value', 'state = region_value');
  execute def;
end;
$$;

-- The production-shaped onboarding save calls evaluate_mort_onboarding.
-- Generic replay has evaluate_onboarding_v2 instead.
do $$
begin
  if to_regprocedure('private.evaluate_mort_onboarding(uuid)') is null
     and to_regprocedure('private.evaluate_onboarding_v2(uuid)') is not null then
    execute $fn$
      create function private.evaluate_mort_onboarding(p_user_id uuid)
      returns jsonb
      language sql
      stable
      security definer
      set search_path = ''
      as $body$
        select private.evaluate_onboarding_v2(p_user_id);
      $body$;
    $fn$;
    execute 'revoke all on function private.evaluate_mort_onboarding(uuid) from public, anon, authenticated';
  end if;
end;
$$;
