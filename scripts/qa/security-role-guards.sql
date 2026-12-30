-- Defensive security assertions for an isolated local database.
-- This script does not target a hosted or production project.
-- It checks that client roles cannot rewrite eligibility fields, that
-- rewarded ads and Spark grants stay closed for teens, and that a client
-- session cannot bypass those guards by setting mort.internal_update.

\set ON_ERROR_STOP on

do $$
begin
  if current_database() is null then
    raise exception 'local database required';
  end if;
end;
$$;

-- Fixture identities. mort.test is the documented sandbox school domain.
insert into auth.users (
  id, email, confirmed_at, email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
  created_at, updated_at, aud, role, invited_at
) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1', 'teen.guard@mort.test', now(), now(), '{}', '{"date_of_birth":"2011-04-01"}', now(), now(), 'authenticated', 'authenticated', null),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2', 'adult.guard@example.com', now(), now(), '{}', '{"date_of_birth":"1990-04-01"}', now(), now(), 'authenticated', 'authenticated', null),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3', 'guardian.guard@example.com', now(), now(), '{}', '{"date_of_birth":"1984-04-01"}', now(), now(), 'authenticated', 'authenticated', null),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4', 'staff.guard@example.com', now(), now(), '{}', '{"date_of_birth":"1980-04-01"}', now(), now(), 'authenticated', 'authenticated', null),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5', 'minorstaff.guard@mort.test', now(), now(), '{}', '{"date_of_birth":"2012-04-01"}', now(), now(), 'authenticated', 'authenticated', null),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6', 'unknown.guard@example.com', now(), now(), '{}', '{}', now(), now(), 'authenticated', 'authenticated', now())
on conflict (id) do nothing;

do $$
declare
  v_has_dob boolean := exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles' and column_name = 'dob'
  );
begin
  update public.profiles set role = 'teen', display_name = 'Teen Guard', account_status = 'active',
    guardian_setup_status = 'not_started' where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
  update public.profiles set role = 'adult', display_name = 'Adult Guard', account_status = 'active'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2';
  update public.profiles set role = 'guardian', display_name = 'Guardian Guard', account_status = 'active'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3';
  update public.profiles set role = 'admin', display_name = 'Staff Guard', account_status = 'active'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4';
  update public.profiles set role = 'teen', display_name = 'Minor Staff', account_status = 'active'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5';
  update public.profiles set role = 'adult', display_name = 'Unknown Dob', account_status = 'active'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6';

  update public.profiles set date_of_birth = date '2011-04-01' where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
  update public.profiles set date_of_birth = date '1990-04-01' where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2';
  update public.profiles set date_of_birth = date '1984-04-01' where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3';
  update public.profiles set date_of_birth = date '1980-04-01' where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4';
  update public.profiles set date_of_birth = date '2012-04-01' where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5';
  update public.profiles set date_of_birth = null where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6';
  if v_has_dob then
    update public.profiles set dob = date_of_birth;
  end if;
end;
$$;

insert into private.user_roles (user_id, role)
values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4', 'admin'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5', 'moderator')
on conflict do nothing;

create or replace function pg_temp.as_user(p_uid uuid)
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
  execute 'set local role authenticated';
end;
$$;

-- Teen cannot rewrite DOB or guardian setup, including with the old GUC bypass.
do $$
declare
  v_dob date;
  v_status text;
begin
  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1');
  begin
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'profiles' and column_name = 'dob'
    ) then
      update public.profiles set dob = date '1990-01-01' where id = auth.uid();
    else
      update public.profiles set date_of_birth = date '1990-01-01' where id = auth.uid();
    end if;
    raise exception 'FAIL teen dob update succeeded';
  exception
    when insufficient_privilege then null;
    when others then
      if sqlerrm not like '%date_of_birth%' and sqlerrm not like '%MORT_DOB%' and sqlerrm not like '%permission denied%' then
        raise;
      end if;
  end;
  begin
    perform set_config('mort.internal_update', 'true', true);
    update public.profiles set guardian_setup_status = 'linked' where id = auth.uid();
    raise exception 'FAIL guardian_setup_status bypass succeeded';
  exception
    when insufficient_privilege then null;
    when others then
      if sqlerrm not like '%guardian_setup_status%' and sqlerrm not like '%permission denied%' then
        raise;
      end if;
  end;
  reset role;
  select coalesce(
           nullif(to_jsonb(p)->>'date_of_birth', '')::date,
           nullif(to_jsonb(p)->>'dob', '')::date
         ),
         guardian_setup_status
    into v_dob, v_status
  from public.profiles p where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
  if v_dob <> date '2011-04-01' or v_status <> 'not_started' then
    raise exception 'FAIL teen eligibility fields changed';
  end if;
end;
$$;

-- Adult, guardian, and staff sessions also cannot rewrite another user's DOB
-- or their own stored DOB.
do $$
declare
  v_uid uuid;
begin
  foreach v_uid in array array[
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2'::uuid,
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3'::uuid,
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4'::uuid
  ]
  loop
    perform pg_temp.as_user(v_uid);
    begin
      update public.profiles
         set date_of_birth = date '2000-01-01'
       where id = auth.uid();
      if exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'profiles' and column_name = 'dob'
      ) then
        update public.profiles set dob = date '2000-01-01' where id = auth.uid();
      end if;
      raise exception 'FAIL dob update succeeded for %', v_uid;
    exception
      when insufficient_privilege then null;
      when others then
        if sqlerrm not like '%date_of_birth%' and sqlerrm not like '%MORT_DOB%' and sqlerrm not like '%permission denied%' then
          raise;
        end if;
    end;
    reset role;
  end loop;
end;
$$;

-- Anonymous callers cannot update profiles.
do $$
begin
  set local role anon;
  begin
    update public.profiles set guardian_setup_status = 'linked'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
    raise exception 'FAIL anon profile update succeeded';
  exception
    when insufficient_privilege then null;
  end;
  reset role;
end;
$$;

-- A normal profile field remains writable by the signed-in owner.
do $$
begin
  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1');
  update public.profiles set display_name = 'Teen Guard Updated' where id = auth.uid();
  if not found then
    raise exception 'FAIL teen display_name update blocked';
  end if;
  reset role;
end;
$$;

-- Server-side definer path can still write eligibility fields.
do $$
begin
  update public.profiles
     set guardian_setup_status = 'invite_pending'
   where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
  if not found then
    raise exception 'FAIL server guardian_setup_status write failed';
  end if;
  update public.profiles
     set guardian_setup_status = 'not_started'
   where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
end;
$$;

-- Rewarded ads and Spark grants.
do $$
declare
  v_allowed boolean;
  v_spark jsonb;
begin
  if to_regprocedure('public.get_ad_eligibility(text,public.ad_format)') is null then
    raise notice 'SKIP ad eligibility RPC absent on this schema';
    return;
  end if;

  if to_regclass('public.user_ad_preferences') is not null then
    insert into public.user_ad_preferences (user_id, ads_consent_ready, personalized_ads_allowed, age_restricted_ads)
    values
      ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1', true, false, true),
      ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2', true, false, false),
      ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6', true, false, true)
    on conflict (user_id) do update
      set ads_consent_ready = excluded.ads_consent_ready;
  end if;

  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1');
  select allowed into v_allowed from public.get_ad_eligibility('job_feed', 'rewarded');
  if coalesce(v_allowed, true) then
    raise exception 'FAIL teen rewarded ads allowed';
  end if;
  if to_regprocedure('public.grant_mort_spark_reward(uuid)') is null then
    raise notice 'SKIP spark grant RPC absent on this schema';
  else
    v_spark := public.grant_mort_spark_reward('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb1');
    if coalesce((v_spark->>'ok')::boolean, true) then
      raise exception 'FAIL teen spark grant allowed';
    end if;
  end if;
  reset role;

  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6');
  select allowed into v_allowed from public.get_ad_eligibility('job_feed', 'rewarded');
  if coalesce(v_allowed, true) then
    raise exception 'FAIL unknown-dob rewarded ads allowed';
  end if;
  reset role;

  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2');
  select allowed into v_allowed from public.get_ad_eligibility('job_feed', 'rewarded');
  if not coalesce(v_allowed, false) then
    raise exception 'FAIL eligible adult rewarded ads denied';
  end if;
  reset role;
end;
$$;

-- Staff helper requires 18+.
do $$
declare
  v_ok boolean;
begin
  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4');
  select private.has_staff_role(array['admin']::public.mort_role[]) into v_ok;
  if not coalesce(v_ok, false) then
    raise exception 'FAIL adult staff grant denied';
  end if;
  reset role;

  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5');
  select private.has_staff_role(array['moderator']::public.mort_role[]) into v_ok;
  if coalesce(v_ok, false) then
    raise exception 'FAIL minor staff grant allowed';
  end if;
  reset role;
end;
$$;

-- Safety Ping helper, when present, answers only for the signed-in recipient.
do $$
declare
  v_visible boolean;
begin
  if to_regprocedure('private.safety_ping_still_visible(uuid,jsonb)') is null then
    raise notice 'SKIP safety_ping_still_visible absent on this schema';
    return;
  end if;
  if to_regclass('public.guardian_links') is not null then
    insert into public.guardian_links (
      teen_user_id, guardian_user_id, status, initiated_by, teen_consent_at, guardian_consent_at
    ) values (
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1',
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3',
      'active',
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1',
      now(), now()
    )
    on conflict (teen_user_id, guardian_user_id) do update
      set status = 'active', teen_consent_at = now(), guardian_consent_at = now();
  end if;
  perform pg_temp.as_user('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3');
  select private.safety_ping_still_visible(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2',
    jsonb_build_object('teen_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1')
  ) into v_visible;
  if coalesce(v_visible, false) then
    raise exception 'FAIL safety ping answered for a different recipient';
  end if;
  select private.safety_ping_still_visible(
    auth.uid(),
    jsonb_build_object('teen_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1')
  ) into v_visible;
  if to_regclass('public.guardian_links') is not null and not coalesce(v_visible, false) then
    raise exception 'FAIL eligible guardian could not see own safety ping';
  end if;
  reset role;
end;
$$;

-- Minor cannot be stored as Adult.
do $$
begin
  begin
    update public.profiles set role = 'adult'
    where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
    raise exception 'FAIL minor adult role accepted';
  exception
    when check_violation then null;
    when others then
      if sqlerrm not like '%MORT_MINOR_ROLE%' and sqlerrm not like '%adult_guardian_admin_age%' then
        raise;
      end if;
  end;
end;
$$;

select 'security-role-guards PASS' as result;
