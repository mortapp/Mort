-- Security and teen-safety completion after PR #155.
-- Forward-only. Does not drop safety objects, disable RLS, or change ages 13-17.
-- Production apply remains an owner decision. Do not apply this file to
-- jxbnrkasktbhtiujkhay from this branch.

-- 1. Client sessions must not bypass eligibility guards by setting a GUC.
-- SECURITY DEFINER RPCs write as the function owner, so they do not need
-- mort.internal_update. A signed-in client can set that custom GUC today.
create or replace function public.protect_profile_eligibility_fields()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_trusted_server boolean :=
    current_user in ('postgres', 'supabase_admin', 'service_role');
  v_old_dob date;
  v_new_dob date;
begin
  if v_trusted_server then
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

revoke all on function public.protect_profile_eligibility_fields() from public, anon, authenticated;

-- Table-level UPDATE defeats earlier column revokes. Keep ordinary profile
-- edits on non-eligibility columns and deny client writes to role, DOB,
-- guardian setup, verification, and account status.
do $$
declare
  v_cols text;
begin
  if to_regclass('public.profiles') is null then
    return;
  end if;

  execute 'revoke update, delete, truncate on table public.profiles from anon, authenticated';

  select string_agg(format('%I', column_name), ', ' order by column_name)
    into v_cols
  from information_schema.columns
  where table_schema = 'public'
    and table_name = 'profiles'
    and column_name in (
      'display_name', 'city', 'state', 'region', 'timezone',
      'payment_preference', 'expo_push_token', 'username', 'avatar_path',
      'bio', 'availability', 'preferred_job_categories', 'approximate_area',
      'goals', 'location_setup_mode', 'transportation_methods',
      'max_travel_distance_miles', 'max_travel_minutes',
      'walking_distance_only', 'guardian_transportation_possible',
      'leaderboard_opt_out'
    );

  if v_cols is not null then
    execute format(
      'grant update (%s) on table public.profiles to authenticated',
      v_cols
    );
  end if;
end;
$$;

-- 2. Ages 13-17 stay teens. A personal email cannot create an Adult minor.
create or replace function private.enforce_profile_minimum_age()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_age integer;
  v_dob date;
begin
  v_dob := coalesce(
    nullif(to_jsonb(new)->>'date_of_birth', '')::date,
    nullif(to_jsonb(new)->>'dob', '')::date
  );

  if v_dob is null then
    if tg_op = 'UPDATE' and coalesce(
      nullif(to_jsonb(old)->>'date_of_birth', '')::date,
      nullif(to_jsonb(old)->>'dob', '')::date
    ) is not null then
      raise exception using errcode = 'check_violation', message = 'MORT_DOB_IMMUTABLE';
    end if;
    return new;
  end if;

  if v_dob > current_date then
    raise exception using errcode = 'check_violation', message = 'MORT_DOB_INVALID';
  end if;

  v_age := private.mort_age_years(v_dob);
  if v_age < 13 then
    raise exception using errcode = 'check_violation', message = 'MORT_MINIMUM_AGE_REQUIRED';
  end if;

  if tg_op = 'UPDATE' then
    if coalesce(
      nullif(to_jsonb(old)->>'date_of_birth', '')::date,
      nullif(to_jsonb(old)->>'dob', '')::date
    ) is not null
    and v_dob is distinct from coalesce(
      nullif(to_jsonb(old)->>'date_of_birth', '')::date,
      nullif(to_jsonb(old)->>'dob', '')::date
    ) then
      raise exception using errcode = 'check_violation', message = 'MORT_DOB_IMMUTABLE';
    end if;
  end if;

  if v_age between 13 and 17 and new.role::text not in ('pending', 'teen') then
    raise exception using errcode = 'check_violation', message = 'MORT_MINOR_ROLE_REQUIRED';
  end if;
  if v_age >= 18 and new.role::text = 'teen' then
    raise exception using errcode = 'check_violation', message = 'MORT_ADULT_ROLE_REQUIRED';
  end if;
  return new;
end;
$$;

revoke all on function private.enforce_profile_minimum_age() from public, anon, authenticated;

-- Stop converting a teen into an Adult because the mailbox is personal.
create or replace function private.transfer_teen_without_school_email(p_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform p_user_id;
  return false;
end;
$$;

revoke all on function private.transfer_teen_without_school_email(uuid) from public, anon, authenticated;
grant execute on function private.transfer_teen_without_school_email(uuid) to service_role;

create or replace function private.enforce_teen_school_email_on_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text;
  v_dob date;
  v_age integer;
begin
  v_dob := coalesce(
    nullif(to_jsonb(new)->>'date_of_birth', '')::date,
    nullif(to_jsonb(new)->>'dob', '')::date
  );
  if v_dob is not null then
    v_age := private.mort_age_years(v_dob);
  end if;

  -- School-email eligibility is enforced by onboarding and email-change
  -- checks. Do not rewrite a minor into an Adult role here.
  if v_age between 13 and 17 and new.role::text = 'adult' then
    raise exception using errcode = 'check_violation', message = 'MORT_MINOR_ROLE_REQUIRED';
  end if;

  return new;
end;
$$;

revoke all on function private.enforce_teen_school_email_on_profile() from public, anon, authenticated;

create or replace function private.enforce_minor_school_email_on_auth_email_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text;
begin
  if new.email is not distinct from old.email then
    return new;
  end if;
  select p.role::text into v_role from public.profiles p where p.id = new.id;
  if v_role = 'teen' and not private.is_school_email(new.email) then
    raise exception using errcode = 'check_violation', message = 'MORT_TEEN_SCHOOL_EMAIL_REQUIRED';
  end if;
  return new;
end;
$$;

revoke all on function private.enforce_minor_school_email_on_auth_email_change() from public, anon, authenticated;

-- Restore any under-18 Adult rows created by the transfer back to teen.
-- School-email enforcement is rechecked by the trigger above.
do $$
declare
  r record;
begin
  if to_regclass('private.teen_adult_email_transfers') is null then
    return;
  end if;
  for r in
    select p.id
    from public.profiles p
    join private.teen_adult_email_transfers t on t.user_id = p.id
    where p.role::text = 'adult'
      and private.mort_age_years(coalesce(
        nullif(to_jsonb(p)->>'date_of_birth', '')::date,
        nullif(to_jsonb(p)->>'dob', '')::date
      )) between 13 and 17
  loop
    update public.profiles
       set role = 'teen', updated_at = now()
     where id = r.id;
  end loop;
end;
$$;

do $$
declare
  v_dob_col text;
begin
  if exists (
    select 1 from pg_constraint
    where conrelid = 'public.profiles'::regclass
      and conname = 'profiles_adult_guardian_admin_age_range'
  ) then
    alter table public.profiles drop constraint profiles_adult_guardian_admin_age_range;
  end if;
  select column_name into v_dob_col
  from information_schema.columns
  where table_schema = 'public' and table_name = 'profiles'
    and column_name in ('dob', 'date_of_birth')
  order by case column_name when 'date_of_birth' then 0 else 1 end
  limit 1;
  if v_dob_col is not null then
    execute format(
      'alter table public.profiles add constraint profiles_adult_guardian_admin_age_range check (role::text not in (''adult'', ''guardian'', ''admin'') or %I is null or date_part(''year'', age(%I)) >= 18)',
      v_dob_col, v_dob_col
    );
  end if;
end;
$$;

-- Onboarding must reject a minor without a school email instead of
-- rewriting the account as Adult.
do $$
declare
  def text;
  new_def text;
begin
  if to_regprocedure('public.save_my_onboarding_account_v2(jsonb,uuid,integer)') is null then
    return;
  end if;
  def := pg_get_functiondef('public.save_my_onboarding_account_v2(jsonb,uuid,integer)'::regprocedure);
  new_def := replace(
    def,
    $old$  if not v_school_email and (chosen_role = 'teen' or selected_role = 'teen') then
    chosen_role := 'adult';
    v_transferred := true;
  end if;$old$,
    $new$  if not v_school_email and (chosen_role = 'teen' or selected_role = 'teen') then
    return jsonb_build_object('ok', false, 'code', 'teen_school_email_required', 'field', 'email');
  end if;$new$
  );
  if new_def <> def then
    execute new_def;
  end if;
end;
$$;

create or replace function public.get_my_teen_email_policy_v1()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text;
  v_role text;
  v_school boolean;
begin
  if v_user_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select u.email into v_email from auth.users u where u.id = v_user_id;
  select p.role::text into v_role from public.profiles p where p.id = v_user_id;
  v_school := private.is_school_email(v_email);
  return jsonb_build_object(
    'ok', true,
    'school_email', v_school,
    'teen_allowed', v_school,
    'role', v_role,
    'transferred_to_adult', false
  );
end;
$$;

revoke all on function public.get_my_teen_email_policy_v1() from public, anon;
grant execute on function public.get_my_teen_email_policy_v1() to authenticated, service_role;

-- 3. Staff authorization fails closed unless the assignee is an active adult.
create or replace function private.has_staff_role(required_roles public.mort_role[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from private.user_roles ur
    join public.profiles profile on profile.id = ur.user_id
    where (select auth.uid()) is not null
      and ur.user_id = (select auth.uid())
      and ur.role = any(required_roles)
      and profile.account_status = 'active'
      and (
        profile.blocked_until is null
        or profile.blocked_until < now()
      )
      and coalesce(
        nullif(to_jsonb(profile)->>'date_of_birth', '')::date,
        nullif(to_jsonb(profile)->>'dob', '')::date
      ) is not null
      and private.mort_age_years(coalesce(
        nullif(to_jsonb(profile)->>'date_of_birth', '')::date,
        nullif(to_jsonb(profile)->>'dob', '')::date
      )) >= 18
  );
$$;

revoke all on function private.has_staff_role(public.mort_role[])
  from public, anon, authenticated;
grant execute on function private.has_staff_role(public.mort_role[])
  to authenticated;
