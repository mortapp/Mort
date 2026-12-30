-- Production-shaped eligibility guards. Pending approval. Do not apply from CI.
-- Revokes client UPDATE on guardian_setup_status and date_of_birth, and adds a
-- trigger so a later table grant cannot reopen those writes.

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles' and column_name = 'guardian_setup_status'
  ) then
    execute 'revoke update (guardian_setup_status) on public.profiles from authenticated, anon';
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles' and column_name = 'date_of_birth'
  ) then
    execute 'revoke update (date_of_birth) on public.profiles from authenticated, anon';
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles' and column_name = 'dob'
  ) then
    execute 'revoke update (dob) on public.profiles from authenticated, anon';
  end if;
end;
$$;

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
    if to_jsonb(old) ? 'date_of_birth' then
      v_old_dob := nullif(to_jsonb(old)->>'date_of_birth', '')::date;
      v_new_dob := nullif(to_jsonb(new)->>'date_of_birth', '')::date;
    elsif to_jsonb(old) ? 'dob' then
      v_old_dob := nullif(to_jsonb(old)->>'dob', '')::date;
      v_new_dob := nullif(to_jsonb(new)->>'dob', '')::date;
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
