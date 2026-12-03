-- The original mobile schema calls the DOB column `dob`; the production
-- onboarding/verification contract uses `date_of_birth`. Keep both names
-- during the compatibility window and synchronize them transactionally.
-- Do not rename or drop `dob`: older clients and retained migrations use it.

alter table public.profiles
  add column if not exists date_of_birth date;

update public.profiles
set date_of_birth = dob
where date_of_birth is null
  and dob is not null;

create or replace function private.sync_profile_dob_compatibility()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if tg_op = 'INSERT' then
    if new.dob is null then
      new.dob := new.date_of_birth;
    elsif new.date_of_birth is null then
      new.date_of_birth := new.dob;
    elsif new.dob is distinct from new.date_of_birth then
      raise exception using
        errcode = 'check_violation',
        message = 'MORT_PROFILE_DOB_CONFLICT';
    end if;
    return new;
  end if;

  if new.dob is distinct from old.dob
     and new.date_of_birth is not distinct from old.date_of_birth then
    new.date_of_birth := new.dob;
  elsif new.date_of_birth is distinct from old.date_of_birth
     and new.dob is not distinct from old.dob then
    new.dob := new.date_of_birth;
  elsif new.dob is distinct from old.dob
     and new.date_of_birth is distinct from old.date_of_birth
     and new.dob is distinct from new.date_of_birth then
    raise exception using
      errcode = 'check_violation',
      message = 'MORT_PROFILE_DOB_CONFLICT';
  end if;

  return new;
end;
$function$;

revoke all on function private.sync_profile_dob_compatibility()
  from public, anon, authenticated;

drop trigger if exists a_profiles_sync_dob_compatibility on public.profiles;
create trigger a_profiles_sync_dob_compatibility
before insert or update of dob, date_of_birth
on public.profiles
for each row
execute function private.sync_profile_dob_compatibility();

comment on column public.profiles.dob is
  'Legacy application DOB field; synchronized with date_of_birth during the compatibility period.';
comment on column public.profiles.date_of_birth is
  'Canonical backend DOB field; synchronized with legacy dob during the compatibility period.';
