-- Keep the canonical age bounds used by the production eligibility RPC
-- compatible with the original migration-chain names used by older writers.
--
-- Production has both pairs. The clean migration chain historically created
-- teen_min_age/teen_max_age, while later RPCs read age_min/age_max. Without
-- this bridge, clean replay reaches an application RPC that dereferences
-- missing jobs row fields.

begin;

alter table public.jobs
  add column if not exists age_min integer not null default 13,
  add column if not exists age_max integer not null default 17;

-- The original application columns are the compatibility source for existing
-- rows. Current production inventory showed the pairs already aligned.
update public.jobs
set age_min = teen_min_age,
    age_max = teen_max_age
where age_min is distinct from teen_min_age
   or age_max is distinct from teen_max_age;

alter table public.jobs
  alter column age_min set default 13,
  alter column age_max set default 17,
  alter column age_min set not null,
  alter column age_max set not null;

create or replace function private.sync_job_age_bounds_compat()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if tg_op = 'INSERT' then
    -- Support old writers that set teen_* and new writers that set age_*.
    -- When both are explicitly non-default and disagree, reject the write.
    if new.age_min is distinct from 13
       and new.teen_min_age is distinct from 13
       and new.age_min is distinct from new.teen_min_age then
      raise exception 'job_age_bounds_mismatch';
    elsif new.teen_min_age is distinct from 13 then
      new.age_min := new.teen_min_age;
    else
      new.teen_min_age := new.age_min;
    end if;

    if new.age_max is distinct from 17
       and new.teen_max_age is distinct from 17
       and new.age_max is distinct from new.teen_max_age then
      raise exception 'job_age_bounds_mismatch';
    elsif new.teen_max_age is distinct from 17 then
      new.age_max := new.teen_max_age;
    else
      new.teen_max_age := new.age_max;
    end if;
  else
    if new.age_min is distinct from old.age_min
       and new.teen_min_age is distinct from old.teen_min_age then
      if new.age_min is distinct from new.teen_min_age then
        raise exception 'job_age_bounds_mismatch';
      end if;
    elsif new.age_min is distinct from old.age_min then
      new.teen_min_age := new.age_min;
    elsif new.teen_min_age is distinct from old.teen_min_age then
      new.age_min := new.teen_min_age;
    end if;

    if new.age_max is distinct from old.age_max
       and new.teen_max_age is distinct from old.teen_max_age then
      if new.age_max is distinct from new.teen_max_age then
        raise exception 'job_age_bounds_mismatch';
      end if;
    elsif new.age_max is distinct from old.age_max then
      new.teen_max_age := new.age_max;
    elsif new.teen_max_age is distinct from old.teen_max_age then
      new.age_max := new.teen_max_age;
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists jobs_sync_age_bounds_compat on public.jobs;
create trigger jobs_sync_age_bounds_compat
before insert or update of age_min, age_max, teen_min_age, teen_max_age
on public.jobs
for each row
execute function private.sync_job_age_bounds_compat();

do $$
begin
  if not exists (
    select 1
    from pg_catalog.pg_constraint constraint_row
    where constraint_row.conrelid = 'public.jobs'::regclass
      and constraint_row.conname = 'jobs_age_bounds_compat_check'
  ) then
    alter table public.jobs
      add constraint jobs_age_bounds_compat_check
      check (
        age_min = teen_min_age
        and age_max = teen_max_age
        and age_min between 13 and 17
        and age_max between age_min and 17
      );
  end if;
end;
$$;

commit;
