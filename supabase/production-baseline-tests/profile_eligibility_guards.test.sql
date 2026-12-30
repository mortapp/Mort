begin;

do $test$
begin
  if has_column_privilege('authenticated', 'public.profiles', 'guardian_setup_status', 'UPDATE') then
    raise exception 'authenticated can still update guardian_setup_status';
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles' and column_name = 'date_of_birth'
  ) and has_column_privilege('authenticated', 'public.profiles', 'date_of_birth', 'UPDATE') then
    raise exception 'authenticated can still update date_of_birth';
  end if;
  if not exists (
    select 1 from pg_trigger
    where tgname = 'profiles_protect_eligibility_fields'
  ) then
    raise exception 'eligibility trigger is missing';
  end if;
end;
$test$;

rollback;
