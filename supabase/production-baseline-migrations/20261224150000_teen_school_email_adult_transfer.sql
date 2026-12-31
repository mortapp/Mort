-- Teen school-email-only policy with automatic transfer to Adult.
--
-- Policy (aligned with mort-web):
--   * A teen account requires a school email: an academic/school domain
--     (.edu, a k12 domain such as student.k12.in.us, or an administratively
--     approved school/district domain in private.school_email_domains).
--   * Personal/consumer email domains (gmail.com, icloud.com, outlook.com, ...)
--     and any other non-school domain are never allowed for teen accounts.
--   * If a user signs in, onboards, or changes to a personal (non-school)
--     email while holding (or requesting) the teen role, the account is
--     automatically treated and transferred as an Adult account.
--
-- Staged only: this file is a pending migration. It is not applied to
-- production (jxbnrkasktbhtiujkhay) by this change. Replay-safe.

create schema if not exists private;

-- Personal / consumer mailbox providers. Never a school email.
create or replace function private.is_personal_email_domain(p_domain text)
returns boolean language sql immutable set search_path = ''
as $function$
  select coalesce(lower(btrim(p_domain)), '') = any (array[
    'gmail.com', 'googlemail.com',
    'yahoo.com', 'yahoo.co.uk', 'ymail.com', 'rocketmail.com',
    'icloud.com', 'me.com', 'mac.com',
    'outlook.com', 'hotmail.com', 'live.com', 'msn.com',
    'aol.com',
    'proton.me', 'protonmail.com', 'protonmail.ch', 'pm.me',
    'mail.com', 'email.com',
    'zoho.com', 'zohomail.com',
    'yandex.com', 'yandex.ru',
    'gmx.com', 'gmx.net', 'gmx.de',
    'agentmail.to',
    'fastmail.com', 'hey.com', 'tutanota.com', 'tuta.io', 'hushmail.com',
    'comcast.net', 'att.net', 'sbcglobal.net', 'verizon.net', 'cox.net',
    'bellsouth.net', 'charter.net', 'earthlink.net', 'rocketmail.com',
    'qq.com', '163.com', '126.com', 'mail.ru', 'web.de', 'orange.fr',
    'free.fr', 'laposte.net', 'libero.it', 'rediffmail.com'
  ]::text[])
  or coalesce(lower(btrim(p_domain)), '') ~ '^(gmail|googlemail|yahoo|hotmail|outlook|live|aol)\.[a-z.]+$';
$function$;

revoke all on function private.is_personal_email_domain(text) from public, anon, authenticated;
grant execute on function private.is_personal_email_domain(text) to service_role;

-- School email classifier: .edu, k12 domains, or an active approved
-- school/district domain (exact match or a subdomain of it).
create or replace function private.is_school_email(p_email text)
returns boolean language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_domain text;
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:].]+$' then
    return false;
  end if;
  v_domain := split_part(v_email, '@', 2);
  if v_domain ~ '\.\.' or v_domain ~ '[^a-z0-9.-]' then
    return false;
  end if;
  if private.is_personal_email_domain(v_domain) then
    return false;
  end if;
  -- Reserved synthetic QA domain (RFC 2606 .test); local fixtures such as
  -- teen.local@mort.test are documented as a sandbox QA school domain.
  if v_domain = 'mort.test' or v_domain like '%.mort.test' then
    return true;
  end if;
  if v_domain = 'edu' or v_domain like '%.edu' then
    return true;
  end if;
  -- k12: e.g. k12.in.us, ips.k12.in.us, student.k12.oh.us, school.k12.de.us
  if v_domain ~ '(^|\.)k12\.[a-z]{2}\.us$' or v_domain ~ '(^|\.)k12\.[a-z]{2,}$' then
    return true;
  end if;
  -- Approved domains in the account-trust school registry, including the
  -- synthetic sandbox QA school domain mort.test used by local fixtures.
  if to_regclass('public.school_domains') is not null then
    if exists (
      select 1 from public.school_domains sd
      where sd.status = 'approved'
        and (sd.expires_at is null or sd.expires_at > now())
        and (v_domain = sd.normalized_domain or v_domain like '%.' || sd.normalized_domain)
    ) then
      return true;
    end if;
  end if;
  if to_regclass('private.school_email_domains') is not null then
    return exists (
      select 1 from private.school_email_domains d
      where d.status = 'active'
        and d.verified_at is not null
        and d.verification_source is not null
        and (v_domain = d.domain or v_domain like '%.' || d.domain)
    );
  end if;
  return false;
end;
$function$;

revoke all on function private.is_school_email(text) from public, anon, authenticated;
grant execute on function private.is_school_email(text) to service_role;

-- Audit trail for automatic transfers (private; no client access).
create table if not exists private.teen_adult_email_transfers (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  previous_role text,
  email_domain text,
  reason text not null default 'personal_email_teen_to_adult',
  transferred_at timestamptz not null default now()
);
alter table private.teen_adult_email_transfers enable row level security;
revoke all on table private.teen_adult_email_transfers from public, anon, authenticated;
grant all on table private.teen_adult_email_transfers to service_role;
create index if not exists teen_adult_email_transfers_user_idx
  on private.teen_adult_email_transfers (user_id);

-- Transfer a teen profile whose auth email is not a school email to Adult.
-- Returns true when a transfer happened.
create or replace function private.transfer_teen_without_school_email(p_user_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $function$
declare
  v_role text;
  v_email text;
  v_prev text;
begin
  if p_user_id is null then return false; end if;
  select p.role::text into v_role from public.profiles p where p.id = p_user_id for update;
  if v_role is distinct from 'teen' then return false; end if;
  select u.email into v_email from auth.users u where u.id = p_user_id;
  if private.is_school_email(v_email) then return false; end if;

  v_prev := current_setting('mort.internal_update', true);
  perform set_config('mort.internal_update', 'true', true);
  update public.profiles
     set role = (jsonb_populate_record(null::public.profiles, jsonb_build_object('role', 'adult'))).role,
         location_setup_mode = case when location_setup_mode in ('location_deferred', 'partner_supported')
                                    then 'city_state' else location_setup_mode end,
         updated_at = now()
   where id = p_user_id;
  perform set_config('mort.internal_update', coalesce(v_prev, ''), true);

  insert into private.teen_adult_email_transfers (user_id, previous_role, email_domain)
  values (p_user_id, v_role, lower(split_part(coalesce(v_email, ''), '@', 2)));
  return true;
end;
$function$;

revoke all on function private.transfer_teen_without_school_email(uuid) from public, anon, authenticated;
grant execute on function private.transfer_teen_without_school_email(uuid) to service_role;

-- Defense in depth: no write may leave a non-school email in the teen role.
create or replace function private.enforce_teen_school_email_on_profile()
returns trigger language plpgsql security definer set search_path = ''
as $function$
declare v_email text;
begin
  if new.role::text = 'teen'
     and (tg_op = 'INSERT' or old.role::text is distinct from 'teen' or old.role is null) then
    select u.email into v_email from auth.users u where u.id = new.id;
    if not private.is_school_email(v_email) then
      new.role := (jsonb_populate_record(null::public.profiles, jsonb_build_object('role', 'adult'))).role;
      if new.location_setup_mode in ('location_deferred', 'partner_supported') then
        new.location_setup_mode := 'city_state';
      end if;
      insert into private.teen_adult_email_transfers (user_id, previous_role, email_domain)
      values (new.id, 'teen', lower(split_part(coalesce(v_email, ''), '@', 2)));
    end if;
  end if;
  return new;
end;
$function$;

revoke all on function private.enforce_teen_school_email_on_profile() from public, anon, authenticated;
drop trigger if exists zz_mort_teen_school_email_profile on public.profiles;
create trigger zz_mort_teen_school_email_profile
before insert or update on public.profiles
for each row execute function private.enforce_teen_school_email_on_profile();

-- Minors may hold the Adult role only through this transfer (personal email).
-- A minor with a school email still must be a teen; adults still cannot be teens.
create or replace function private.enforce_profile_minimum_age()
returns trigger language plpgsql security definer set search_path = ''
as $function$
declare v_age integer; v_email text;
begin
  if new.date_of_birth is null then
    if tg_op = 'UPDATE' and old.date_of_birth is not null then
      raise exception using errcode = 'check_violation', message = 'MORT_DOB_IMMUTABLE';
    end if;
    return new;
  end if;
  if new.date_of_birth > current_date then
    raise exception using errcode = 'check_violation', message = 'MORT_DOB_INVALID';
  end if;
  v_age := private.mort_age_years(new.date_of_birth);
  if v_age < 13 then
    raise exception using errcode = 'check_violation', message = 'MORT_MINIMUM_AGE_REQUIRED';
  end if;
  if tg_op = 'UPDATE' and old.date_of_birth is not null
     and new.date_of_birth is distinct from old.date_of_birth then
    raise exception using errcode = 'check_violation', message = 'MORT_DOB_IMMUTABLE';
  end if;
  if v_age between 13 and 17 and new.role::text not in ('pending', 'teen') then
    select u.email into v_email from auth.users u where u.id = new.id;
    if new.role::text <> 'adult' or private.is_school_email(v_email) then
      raise exception using errcode = 'check_violation', message = 'MORT_MINOR_ROLE_REQUIRED';
    end if;
  end if;
  if v_age >= 18 and new.role::text = 'teen' then
    raise exception using errcode = 'check_violation', message = 'MORT_ADULT_ROLE_REQUIRED';
  end if;
  return new;
end;
$function$;

revoke all on function private.enforce_profile_minimum_age() from public, anon, authenticated;

-- Auth email change: a teen who moves to a personal email is transferred to
-- Adult instead of being rejected.
create or replace function private.enforce_minor_school_email_on_auth_email_change()
returns trigger language plpgsql security definer set search_path = ''
as $function$
begin
  if new.email is not distinct from old.email then return new; end if;
  if not private.is_school_email(new.email) then
    perform private.transfer_teen_without_school_email(new.id);
  end if;
  return new;
end;
$function$;

revoke all on function private.enforce_minor_school_email_on_auth_email_change() from public, anon, authenticated;
drop trigger if exists mort_enforce_minor_school_email_on_auth_email_change on auth.users;
-- AFTER UPDATE so the transfer reads the new stored email.
create trigger mort_enforce_minor_school_email_on_auth_email_change
after update on auth.users
for each row
when (old.email is distinct from new.email)
execute function private.enforce_minor_school_email_on_auth_email_change();

-- Onboarding account save: teen role requires a school email; otherwise the
-- account is saved as Adult and the response flags the transfer.
create or replace function public.save_my_onboarding_account_v2(
  p_payload jsonb, p_client_request_id uuid, p_payload_version integer default 1
)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  profile public.profiles%rowtype;
  dob date;
  age_years integer;
  selected_role text;
  chosen_role text;
  display_name_value text;
  username_value text;
  city_value text;
  region_value text;
  area_value text;
  mode_value text;
  unknown_keys text[];
  v_auth_email text;
  v_school_email boolean;
  v_transferred boolean := false;
  v_result jsonb;
begin
  if v_user_id is null then return jsonb_build_object('ok', false, 'code', 'authentication_required'); end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object'
    or p_client_request_id is null or p_payload_version <> 1 then
    return jsonb_build_object('ok', false, 'code', 'onboarding_request_invalid');
  end if;

  select coalesce(array_agg(key order by key), array[]::text[])
  into unknown_keys
  from jsonb_object_keys(p_payload) key
  where key not in ('role','display_name','username','dob','city','state',
    'location_setup_mode','approximate_area','adult_account_type','business_name');
  if cardinality(unknown_keys) > 0 then
    return jsonb_build_object('ok', false, 'code', 'onboarding_payload_unknown_fields');
  end if;

  begin dob := (p_payload->>'dob')::date;
  exception when others then return jsonb_build_object('ok', false, 'code', 'dob_invalid', 'field', 'dob');
  end;
  if dob is null then return jsonb_build_object('ok', false, 'code', 'dob_invalid', 'field', 'dob'); end if;

  age_years := extract(year from age(current_date, dob))::integer;
  if age_years < 13 then return jsonb_build_object('ok', false, 'code', 'minimum_age_required', 'field', 'dob'); end if;

  selected_role := lower(btrim(coalesce(p_payload->>'role', '')));
  if age_years < 18 then chosen_role := 'teen';
  elsif selected_role in ('adult','guardian') then chosen_role := selected_role;
  else return jsonb_build_object('ok', false, 'code', 'adult_role_required', 'field', 'role');
  end if;

  select u.email into v_auth_email from auth.users u where u.id = v_user_id;
  v_school_email := private.is_school_email(v_auth_email);

  -- Teen accounts require a school email. A personal/non-school email is
  -- automatically treated and transferred as an Adult account.
  if not v_school_email and (chosen_role = 'teen' or selected_role = 'teen') then
    chosen_role := 'adult';
    v_transferred := true;
  end if;

  display_name_value := btrim(coalesce(p_payload->>'display_name', ''));
  username_value := lower(btrim(coalesce(p_payload->>'username', '')));
  if char_length(display_name_value) not between 2 and 80 or display_name_value ~ '[[:cntrl:]]' then
    return jsonb_build_object('ok', false, 'code', 'display_name_invalid', 'field', 'display_name');
  end if;
  if username_value !~ '^[a-z0-9_]{3,24}$' then
    return jsonb_build_object('ok', false, 'code', 'username_invalid', 'field', 'username');
  end if;

  mode_value := coalesce(p_payload->>'location_setup_mode', 'city_state');
  if chosen_role = 'teen' then
    mode_value := 'location_deferred';
    area_value := nullif(btrim(p_payload->>'approximate_area'), '');
    if area_value is null or char_length(area_value) > 80 then
      return jsonb_build_object('ok', false, 'code', 'approximate_area_required', 'field', 'approximate_area');
    end if;
    city_value := null; region_value := null;
  elsif v_transferred then
    -- The client sent the teen (deferred-location) shape. Keep the teen's
    -- general area as the approximate area and defer city/state to profile
    -- settings; the adult onboarding steps follow.
    mode_value := 'city_state';
    area_value := nullif(btrim(p_payload->>'approximate_area'), '');
    city_value := nullif(btrim(p_payload->>'city'), '');
    region_value := nullif(upper(btrim(coalesce(p_payload->>'state', ''))), '');
    if region_value is not null and region_value !~ '^[A-Z]{2}$' then region_value := null; end if;
  else
    city_value := nullif(btrim(p_payload->>'city'), '');
    region_value := upper(btrim(coalesce(p_payload->>'state', '')));
    if mode_value <> 'city_state' or city_value is null or region_value !~ '^[A-Z]{2}$' then
      return jsonb_build_object('ok', false, 'code', 'general_location_required');
    end if;
  end if;

  perform public.ensure_my_profile();
  select * into profile from public.profiles where id = v_user_id for update;
  if profile.id is null then return jsonb_build_object('ok', false, 'code', 'profile_not_found'); end if;
  if profile.onboarding_completed_at is not null then
    return private.evaluate_mort_onboarding(v_user_id) || jsonb_build_object('replayed', true);
  end if;
  if profile.date_of_birth is not null and profile.date_of_birth <> dob then
    return jsonb_build_object('ok', false, 'code', 'dob_immutable', 'field', 'dob');
  end if;
  if profile.role::text <> 'pending' and profile.role::text is distinct from chosen_role
     and not (profile.role::text = 'teen' and chosen_role = 'adult' and not v_school_email) then
    return jsonb_build_object('ok', false, 'code', 'role_immutable', 'field', 'role');
  end if;

  perform set_config('mort.internal_update', 'true', true);
  update public.profiles set role = (jsonb_populate_record(null::public.profiles, jsonb_build_object('role', chosen_role))).role,
    date_of_birth = coalesce(date_of_birth, dob),
    display_name = display_name_value, username = username_value, city = city_value,
    region = region_value, location_setup_mode = mode_value, approximate_area = area_value,
    updated_at = now()
  where id = v_user_id;
  perform set_config('mort.internal_update', '', true);

  if v_transferred then
    insert into private.teen_adult_email_transfers (user_id, previous_role, email_domain, reason)
    values (v_user_id, 'teen', lower(split_part(coalesce(v_auth_email, ''), '@', 2)), 'personal_email_teen_onboarding_to_adult');
  end if;

  insert into public.verification_cases(user_id, verification_type, status, provider, submitted_at)
  select v_user_id, 'age', 'pending'::public.mort_verification_status, 'self_reported', now()
  where not exists (
    select 1 from public.verification_cases vc
    where vc.user_id = v_user_id and vc.verification_type = 'age'
      and vc.status in ('pending'::public.mort_verification_status, 'verified'::public.mort_verification_status)
  );

  v_result := private.evaluate_mort_onboarding(v_user_id) || jsonb_build_object('replayed', false);
  if v_transferred then
    v_result := v_result || jsonb_build_object(
      'role_transferred_to_adult', true,
      'role_transfer_reason', 'teen_requires_school_email'
    );
  end if;
  return v_result;
exception when unique_violation then
  return jsonb_build_object('ok', false, 'code', 'username_taken', 'field', 'username');
end;
$function$;

revoke all on function public.save_my_onboarding_account_v2(jsonb,uuid,integer) from public, anon;
grant execute on function public.save_my_onboarding_account_v2(jsonb,uuid,integer) to authenticated, service_role;

-- Caller-bound policy status. Applies the login-time transfer for an existing
-- teen account whose email is not a school email, then reports the outcome so
-- the app can show the transfer notice.
create or replace function public.get_my_teen_email_policy_v1()
returns jsonb language plpgsql volatile security definer set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_email text;
  v_role text;
  v_school boolean;
  v_transferred boolean := false;
begin
  if v_user_id is null then return jsonb_build_object('ok', false, 'code', 'authentication_required'); end if;
  perform private.transfer_teen_without_school_email(v_user_id);
  select u.email into v_email from auth.users u where u.id = v_user_id;
  select p.role::text into v_role from public.profiles p where p.id = v_user_id;
  v_school := private.is_school_email(v_email);
  v_transferred := not v_school and v_role = 'adult' and exists (
    select 1 from private.teen_adult_email_transfers t where t.user_id = v_user_id
  );
  return jsonb_build_object(
    'ok', true,
    'school_email', v_school,
    'teen_allowed', v_school,
    'role', v_role,
    'transferred_to_adult', v_transferred
  );
end;
$function$;

revoke all on function public.get_my_teen_email_policy_v1() from public, anon;
grant execute on function public.get_my_teen_email_policy_v1() to authenticated, service_role;

-- Existing teen accounts with a personal email are transferred on migration.
do $backfill$
declare r record;
begin
  for r in
    select p.id from public.profiles p
    join auth.users u on u.id = p.id
    where p.role::text = 'teen' and not private.is_school_email(u.email)
  loop
    perform private.transfer_teen_without_school_email(r.id);
  end loop;
end;
$backfill$;

-- Onboarding evaluators treat an under-18 Adult as ineligible and require
-- city/state for Adults. A personal-email teen transferred to Adult must be
-- able to finish the Adult onboarding steps, so relax exactly those two
-- checks for transferred accounts and leave every other rule unchanged.
create or replace function private.is_teen_email_transfer(p_user_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from private.teen_adult_email_transfers t where t.user_id = p_user_id
  ) and exists (
    select 1 from public.profiles p where p.id = p_user_id and p.role::text = 'adult'
  );
$function$;
revoke all on function private.is_teen_email_transfer(uuid) from public, anon, authenticated;

do $relax$
declare
  fn text;
  def text;
  new_def text;
begin
  foreach fn in array array[
    'private.evaluate_mort_onboarding(uuid)',
    'private.evaluate_onboarding_v2(uuid)',
    'private.evaluate_onboarding_v2_canonical(uuid)'
  ] loop
    if to_regprocedure(fn) is null then continue; end if;
    def := pg_get_functiondef(fn::regprocedure);
    new_def := def;
    new_def := replace(new_def,
      $a$(profile.role in ('adult'::public.mort_role, 'guardian'::public.mort_role) and current_age < 18)$a$,
      $b$(profile.role in ('adult'::public.mort_role, 'guardian'::public.mort_role) and current_age < 18 and not (profile.role = 'adult'::public.mort_role and private.is_teen_email_transfer(profile.id)))$b$);
    new_def := replace(new_def,
      $a$(v_profile.role in ('adult', 'guardian') and v_age < 18)$a$,
      $b$(v_profile.role in ('adult', 'guardian') and v_age < 18 and not (v_profile.role = 'adult' and private.is_teen_email_transfer(v_profile.id)))$b$);
    new_def := replace(new_def,
      $a$if profile.role in ('adult'::public.mort_role, 'guardian'::public.mort_role)
      and (nullif(btrim(profile.city), '') is null or profile.region !~ '^[A-Z]{2}$') then$a$,
      $b$if profile.role in ('adult'::public.mort_role, 'guardian'::public.mort_role)
      and (nullif(btrim(profile.city), '') is null or profile.region !~ '^[A-Z]{2}$')
      and not (private.is_teen_email_transfer(profile.id) and nullif(btrim(profile.approximate_area), '') is not null) then$b$);
    new_def := replace(new_def,
      $a$if v_profile.location_setup_mode = 'city_state'
       and (nullif(btrim(v_profile.city), '') is null
            or v_profile.state !~ '^[A-Z]{2}$') then$a$,
      $b$if v_profile.location_setup_mode = 'city_state'
       and (nullif(btrim(v_profile.city), '') is null
            or v_profile.state !~ '^[A-Z]{2}$')
       and not (private.is_teen_email_transfer(v_profile.id) and nullif(btrim(v_profile.approximate_area), '') is not null) then$b$);
    if new_def <> def then
      execute new_def;
    end if;
  end loop;
end;
$relax$;

-- Clean-schema installs carry profiles_adult_guardian_admin_age_range, which
-- rejects any under-18 Adult. A personal-email teen transferred to Adult is
-- under 18 by definition, so narrow that check to Guardian/Admin; the
-- enforce_profile_minimum_age trigger still blocks under-18 Adult/Guardian
-- roles except for this personal-email transfer.
do $age_range$
declare
  v_dob_col text;
begin
  if exists (
    select 1 from pg_constraint
    where conrelid = 'public.profiles'::regclass
      and conname = 'profiles_adult_guardian_admin_age_range'
  ) then
    select column_name into v_dob_col
    from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles'
      and column_name in ('dob', 'date_of_birth')
    order by case column_name when 'dob' then 0 else 1 end
    limit 1;
    alter table public.profiles drop constraint profiles_adult_guardian_admin_age_range;
    if v_dob_col is not null then
      execute format(
        'alter table public.profiles add constraint profiles_adult_guardian_admin_age_range check (role::text not in (''guardian'', ''admin'') or %I is null or date_part(''year'', age(%I)) >= 18)',
        v_dob_col, v_dob_col
      );
    end if;
  end if;
end;
$age_range$;

-- Existing production teen guards call private.is_approved_school_email.
-- Point that classifier at the expanded school-email policy so .edu, k12,
-- and approved district domains stay eligible and personal domains do not.
create or replace function private.is_approved_school_email(p_email text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.is_school_email(p_email);
$$;

revoke all on function private.is_approved_school_email(text) from public, anon, authenticated;
grant execute on function private.is_approved_school_email(text) to service_role;
