-- Production-shaped catalogs can have ad preference rows without the
-- eligibility RPCs. Install the same fail-closed checks used by the generic
-- chain. Does not enable ads. Ages 13-17 stay ineligible for rewarded ads.

do $$
begin
  if to_regtype('public.ad_format') is null then
    create type public.ad_format as enum ('banner', 'interstitial', 'rewarded', 'native', 'app_open');
  end if;
end;
$$;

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
as $$
declare
  v_uid uuid := (select auth.uid());
  v_role text;
  v_dob date;
  v_ad_free boolean := false;
  v_consent_ready boolean := false;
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
    select prefs.ads_consent_ready
      into v_consent_ready
    from public.user_ad_preferences prefs
    where prefs.user_id = v_uid;
  end if;
  v_consent_ready := coalesce(v_consent_ready, false);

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

  return query select true, 'Eligible.'::text, true;
end;
$$;

revoke execute on function public.get_ad_eligibility(text, public.ad_format) from public, anon;
grant execute on function public.get_ad_eligibility(text, public.ad_format) to authenticated, service_role;

do $$
begin
  -- Do not replace an existing Spark grant function. Only install a
  -- fail-closed teen denial when the production-shaped catalog has no RPC.
  if to_regprocedure('public.grant_mort_spark_reward(uuid)') is not null then
    return;
  end if;
  if to_regclass('public.mort_spark_grants') is null then
    return;
  end if;

  execute $fn$
    create or replace function public.grant_mort_spark_reward(p_client_request_id uuid)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
    as $body$
    declare
      v_uid uuid := (select auth.uid());
      v_role text;
      v_dob date;
    begin
      if v_uid is null then
        return jsonb_build_object('ok', false, 'code', 'not_authenticated');
      end if;
      select p.role::text,
             coalesce(
               nullif(to_jsonb(p)->>'date_of_birth', '')::date,
               nullif(to_jsonb(p)->>'dob', '')::date
             )
        into v_role, v_dob
      from public.profiles p
      where p.id = v_uid;
      if v_role = 'teen' or v_dob is null or v_dob > (current_date - interval '18 years') then
        return jsonb_build_object('ok', false, 'code', 'rewarded_ads_disabled_for_teen');
      end if;
      return jsonb_build_object('ok', false, 'code', 'spark_rewards_disabled');
    end;
    $body$;
  $fn$;

  execute 'revoke execute on function public.grant_mort_spark_reward(uuid) from public, anon';
  execute 'grant execute on function public.grant_mort_spark_reward(uuid) to authenticated, service_role';
end;
$$;
