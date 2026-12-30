-- Server-enforced youth work eligibility for ages 13-17.
-- Rules are data-driven, versioned, and marked draft_attorney_review / unapproved.
-- Controls key off date of birth, not role, so an under-18 Adult account cannot bypass them.
-- Production-baseline path. Pending owner approval. Do not apply to production from this change.
-- Does not change Guardian Mode optionality, payments, or published legal document text.

-- Youth work eligibility engine. Conservative Indianapolis / Indiana defaults.
-- Rule set is versioned and marked draft_attorney_review. Not counsel-approved.

create schema if not exists private;

create table if not exists public.jurisdiction_safety_policies (
  id uuid primary key default gen_random_uuid(),
  country_code text not null,
  region_code text,
  minimum_teen_age integer not null default 13,
  maximum_teen_age integer not null default 17,
  prohibited_categories text[] not null default '{}',
  curfew_start time,
  curfew_end time,
  policy_status text not null default 'draft_legal_review',
  enabled boolean not null default false,
  effective_from timestamptz not null default now(),
  effective_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.jurisdiction_safety_policies
  add column if not exists locality_code text,
  add column if not exists timezone_name text not null default 'America/Indiana/Indianapolis',
  add column if not exists rule_set_version text,
  add column if not exists review_status text not null default 'draft_attorney_review',
  add column if not exists enforcement_enabled boolean not null default false,
  add column if not exists public_safety_curfew_enabled boolean not null default false,
  add column if not exists school_day_start time not null default time '07:00',
  add column if not exists school_day_end time not null default time '15:30',
  add column if not exists counsel_review_required boolean not null default true;

alter table public.jurisdiction_safety_policies
  drop constraint if exists jurisdiction_safety_policy_status_check;
alter table public.jurisdiction_safety_policies
  add constraint jurisdiction_safety_policy_status_check
  check (policy_status in ('draft_legal_review', 'draft_attorney_review', 'approved', 'retired'));

alter table public.jurisdiction_safety_policies
  drop constraint if exists jurisdiction_safety_review_status_check;
alter table public.jurisdiction_safety_policies
  add constraint jurisdiction_safety_review_status_check
  check (review_status in ('draft_attorney_review', 'unapproved', 'retired'));

create table if not exists public.youth_work_rule_sets (
  id uuid primary key default gen_random_uuid(),
  version_label text not null unique,
  jurisdiction_policy_id uuid references public.jurisdiction_safety_policies(id) on delete restrict,
  review_status text not null default 'draft_attorney_review',
  enforcement_enabled boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  constraint youth_work_rule_sets_review_check
    check (review_status in ('draft_attorney_review', 'unapproved', 'retired'))
);

create table if not exists public.youth_work_category_rules (
  id uuid primary key default gen_random_uuid(),
  rule_set_id uuid not null references public.youth_work_rule_sets(id) on delete cascade,
  age_band text not null,
  category_key text not null,
  decision text not null,
  counsel_flag text,
  unique (rule_set_id, age_band, category_key),
  constraint youth_work_category_age_band_check
    check (age_band in ('13', '14_15', '16_17')),
  constraint youth_work_category_decision_check
    check (decision in ('allow', 'deny'))
);

create table if not exists public.youth_work_hour_rules (
  id uuid primary key default gen_random_uuid(),
  rule_set_id uuid not null references public.youth_work_rule_sets(id) on delete cascade,
  age_band text not null,
  max_daily_hours_school_day numeric(4,2),
  max_daily_hours_nonschool_day numeric(4,2),
  max_weekly_hours_school_week numeric(5,2),
  max_weekly_hours_nonschool_week numeric(5,2),
  earliest_start time,
  latest_end time,
  summer_latest_end time,
  school_hours_prohibited boolean not null default false,
  require_schedule boolean not null default true,
  unique (rule_set_id, age_band),
  constraint youth_work_hour_age_band_check
    check (age_band in ('13', '14_15', '16_17'))
);

create table if not exists public.youth_work_curfew_rules (
  id uuid primary key default gen_random_uuid(),
  rule_set_id uuid not null references public.youth_work_rule_sets(id) on delete cascade,
  min_age integer not null,
  max_age integer not null,
  public_safety_mode boolean not null default false,
  weekday_end time,
  friday_saturday_end time,
  weekend_morning_end time,
  morning_end time not null default time '05:00',
  unique (rule_set_id, min_age, max_age, public_safety_mode)
);

create table if not exists public.youth_work_hazard_terms (
  id uuid primary key default gen_random_uuid(),
  rule_set_id uuid not null references public.youth_work_rule_sets(id) on delete cascade,
  term text not null,
  applies_to_age_bands text[] not null default array['13','14_15','16_17'],
  unique (rule_set_id, term)
);

create table if not exists public.school_calendar_days (
  id uuid primary key default gen_random_uuid(),
  locality_code text not null default 'indianapolis',
  calendar_date date not null,
  is_school_day boolean not null,
  source_label text not null default 'default_weekday_rule',
  unique (locality_code, calendar_date)
);

create index if not exists youth_work_category_rules_lookup_idx
  on public.youth_work_category_rules(rule_set_id, age_band, category_key);
create index if not exists school_calendar_days_lookup_idx
  on public.school_calendar_days(locality_code, calendar_date);

alter table public.youth_work_rule_sets enable row level security;
alter table public.youth_work_category_rules enable row level security;
alter table public.youth_work_hour_rules enable row level security;
alter table public.youth_work_curfew_rules enable row level security;
alter table public.youth_work_hazard_terms enable row level security;
alter table public.school_calendar_days enable row level security;
alter table public.jurisdiction_safety_policies enable row level security;

revoke all on public.youth_work_rule_sets from public, anon, authenticated;
revoke all on public.youth_work_category_rules from public, anon, authenticated;
revoke all on public.youth_work_hour_rules from public, anon, authenticated;
revoke all on public.youth_work_curfew_rules from public, anon, authenticated;
revoke all on public.youth_work_hazard_terms from public, anon, authenticated;
revoke all on public.school_calendar_days from public, anon, authenticated;

create or replace function private.youth_normalize_category(p_category text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case lower(btrim(coalesce(p_category, '')))
    when 'yard_work' then 'lawn care'
    when 'lawn care' then 'lawn care'
    when 'pet_care' then 'pet care'
    when 'pet care' then 'pet care'
    when 'dog walking' then 'dog walking'
    when 'household_help' then 'cleaning'
    when 'cleaning' then 'cleaning'
    when 'organization' then 'organization'
    when 'moving_help' then 'moving/light lifting'
    when 'moving/light lifting' then 'moving/light lifting'
    when 'tech_help' then 'technology help'
    when 'technology help' then 'technology help'
    when 'tutoring' then 'tutoring'
    when 'snow removal' then 'snow removal'
    when 'trash and recycling' then 'trash and recycling'
    when 'errands' then 'errands'
    when 'event setup' then 'event setup'
    when 'car washing' then 'car washing'
    when 'painting/light maintenance' then 'painting/light maintenance'
    when 'delivery where legally appropriate' then 'delivery where legally appropriate'
    when 'other' then 'other safe local work'
    when 'other safe local work' then 'other safe local work'
    else null
  end;
$$;

create or replace function private.youth_age_band(p_age integer)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_age = 13 then '13'
    when p_age between 14 and 15 then '14_15'
    when p_age between 16 and 17 then '16_17'
    else null
  end;
$$;

create or replace function private.youth_profile_dob(p_profile public.profiles)
returns date
language sql
stable
set search_path = ''
as $$
  select coalesce(
    nullif(to_jsonb(p_profile)->>'date_of_birth', '')::date,
    nullif(to_jsonb(p_profile)->>'dob', '')::date
  );
$$;

create or replace function private.youth_labor_day(p_year integer)
returns date
language sql
immutable
set search_path = ''
as $$
  select d::date
  from generate_series(make_date(p_year, 9, 1), make_date(p_year, 9, 7), interval '1 day') as d
  where extract(isodow from d) = 1
  limit 1;
$$;

create or replace function private.youth_is_summer_hours_window(p_local_date date)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_local_date >= make_date(extract(year from p_local_date)::integer, 6, 1)
     and p_local_date <= private.youth_labor_day(extract(year from p_local_date)::integer);
$$;

create or replace function private.youth_is_school_day(p_local_date date, p_locality text default 'indianapolis')
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  v_flag boolean;
begin
  select is_school_day into v_flag
  from public.school_calendar_days
  where locality_code = coalesce(p_locality, 'indianapolis')
    and calendar_date = p_local_date;
  if found then
    return v_flag;
  end if;
  -- Conservative default: weekends are not school days. Summer window
  -- weekdays are treated as non-school unless the calendar marks them.
  -- Other weekdays are treated as school days.
  if extract(isodow from p_local_date) >= 6 then
    return false;
  end if;
  if private.youth_is_summer_hours_window(p_local_date) then
    return false;
  end if;
  return true;
end;
$$;

create or replace function private.youth_school_week(p_local_date date, p_locality text default 'indianapolis')
returns boolean
language sql
stable
set search_path = ''
as $$
  -- Apply the stricter federal-style test: any school day in the Sunday-Saturday week.
  select exists (
    select 1
    from generate_series(
      p_local_date - extract(dow from p_local_date)::integer,
      p_local_date - extract(dow from p_local_date)::integer + 6,
      interval '1 day'
    ) as d
    where private.youth_is_school_day(d::date, p_locality)
  );
$$;

create or replace function private.youth_active_rule_set()
returns public.youth_work_rule_sets
language plpgsql
stable
set search_path = ''
as $$
declare
  v_set public.youth_work_rule_sets%rowtype;
begin
  select rs.* into v_set
  from public.youth_work_rule_sets rs
  join public.jurisdiction_safety_policies policy
    on policy.id = rs.jurisdiction_policy_id
  where rs.enforcement_enabled
    and rs.review_status in ('draft_attorney_review', 'unapproved')
    and policy.enforcement_enabled
    and policy.review_status in ('draft_attorney_review', 'unapproved')
    and policy.country_code = 'US'
    and policy.region_code = 'IN'
    and coalesce(policy.locality_code, 'indianapolis') = 'indianapolis'
  order by rs.created_at desc
  limit 1;
  return v_set;
end;
$$;

create or replace function private.evaluate_youth_work_rules(
  p_age integer,
  p_category text,
  p_title text,
  p_summary text,
  p_description text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_estimated_minutes integer,
  p_teen_id uuid,
  p_job_id uuid,
  p_now timestamptz default now()
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_band text;
  v_category text;
  v_set public.youth_work_rule_sets%rowtype;
  v_policy public.jurisdiction_safety_policies%rowtype;
  v_decision text;
  v_hours public.youth_work_hour_rules%rowtype;
  v_tz text := 'America/Indiana/Indianapolis';
  v_start_local timestamp;
  v_end_local timestamp;
  v_local_date date;
  v_duration_hours numeric;
  v_school_day boolean;
  v_school_week boolean;
  v_daily_cap numeric;
  v_weekly_cap numeric;
  v_existing_day numeric := 0;
  v_existing_week numeric := 0;
  v_content text;
  v_term text;
  v_curfew public.youth_work_curfew_rules%rowtype;
  v_public_safety boolean := false;
  v_start_time time;
  v_end_time time;
  v_dow integer;
  v_latest time;
begin
  if p_age is null then
    return jsonb_build_object('eligible', false, 'code', 'unknown_age',
      'message', 'Age is required before this job can be shown or accepted.');
  end if;
  if p_age >= 18 then
    return jsonb_build_object('eligible', true, 'code', 'eligible',
      'message', 'Adult accounts are outside teen work-hour rules.');
  end if;
  if p_age < 13 then
    return jsonb_build_object('eligible', false, 'code', 'under_minimum_age',
      'message', 'MORT marketplace work is limited to ages 13 through 17.');
  end if;

  v_band := private.youth_age_band(p_age);
  if v_band is null then
    return jsonb_build_object('eligible', false, 'code', 'unknown_age',
      'message', 'Age is required before this job can be shown or accepted.');
  end if;

  v_set := private.youth_active_rule_set();
  if v_set.id is null then
    return jsonb_build_object('eligible', false, 'code', 'youth_rules_unavailable',
      'message', 'Youth work rules are unavailable, so this job cannot be offered.');
  end if;

  select * into v_policy from public.jurisdiction_safety_policies where id = v_set.jurisdiction_policy_id;
  v_tz := coalesce(v_policy.timezone_name, v_tz);
  v_public_safety := coalesce(v_policy.public_safety_curfew_enabled, false);

  v_category := private.youth_normalize_category(p_category);
  if v_category is null then
    return jsonb_build_object('eligible', false, 'code', 'unknown_job_category',
      'message', 'This job category is not recognized, so it cannot be offered.');
  end if;

  select decision into v_decision
  from public.youth_work_category_rules
  where rule_set_id = v_set.id
    and age_band = v_band
    and category_key = v_category;
  if v_decision is distinct from 'allow' then
    return jsonb_build_object('eligible', false, 'code', 'category_not_allowed_for_age',
      'message', 'This job category is not available for your age group.');
  end if;

  v_content := lower(concat_ws(' ', p_title, p_summary, p_description, p_category));
  for v_term in
    select term from public.youth_work_hazard_terms
    where rule_set_id = v_set.id
      and v_band = any(applies_to_age_bands)
  loop
    if v_content like '%' || lower(v_term) || '%' then
      return jsonb_build_object('eligible', false, 'code', 'hazardous_work_blocked',
        'message', 'This job includes work that is blocked for your age group.');
    end if;
  end loop;

  select * into v_hours
  from public.youth_work_hour_rules
  where rule_set_id = v_set.id and age_band = v_band;

  if p_starts_at is null or p_ends_at is null then
    if coalesce(v_hours.require_schedule, true) then
      if p_starts_at is not null and p_estimated_minutes is not null and p_estimated_minutes > 0 then
        p_ends_at := p_starts_at + make_interval(mins => p_estimated_minutes);
      else
        return jsonb_build_object('eligible', false, 'code', 'schedule_required',
          'message', 'This job needs a start and end time before it can be offered.');
      end if;
    end if;
  end if;

  if p_starts_at is not null and p_ends_at is not null then
    v_start_local := p_starts_at at time zone v_tz;
    v_end_local := p_ends_at at time zone v_tz;
    v_local_date := v_start_local::date;
    v_duration_hours := extract(epoch from (p_ends_at - p_starts_at)) / 3600.0;
    if v_duration_hours <= 0 then
      return jsonb_build_object('eligible', false, 'code', 'invalid_job_schedule',
        'message', 'This job schedule is not valid.');
    end if;
    if v_end_local::date <> v_local_date then
      return jsonb_build_object('eligible', false, 'code', 'overnight_work_blocked',
        'message', 'Overnight work is not available.');
    end if;

    v_school_day := private.youth_is_school_day(v_local_date, coalesce(v_policy.locality_code, 'indianapolis'));
    v_school_week := private.youth_school_week(v_local_date, coalesce(v_policy.locality_code, 'indianapolis'));
    v_start_time := v_start_local::time;
    v_end_time := v_end_local::time;

    if coalesce(v_hours.school_hours_prohibited, false) and v_school_day then
      if v_start_time < coalesce(v_policy.school_day_end, time '15:30')
         and v_end_time > coalesce(v_policy.school_day_start, time '07:00') then
        return jsonb_build_object('eligible', false, 'code', 'school_hours_blocked',
          'message', 'This job overlaps school hours.');
      end if;
    end if;

    if v_hours.earliest_start is not null and v_start_time < v_hours.earliest_start then
      return jsonb_build_object('eligible', false, 'code', 'outside_allowed_hours',
        'message', 'This job starts earlier than the allowed hours for your age.');
    end if;
    v_latest := v_hours.latest_end;
    if v_hours.summer_latest_end is not null and private.youth_is_summer_hours_window(v_local_date) then
      v_latest := v_hours.summer_latest_end;
    end if;
    if v_latest is not null and v_end_time > v_latest then
      return jsonb_build_object('eligible', false, 'code', 'outside_allowed_hours',
        'message', 'This job ends later than the allowed hours for your age.');
    end if;

    v_daily_cap := case when v_school_day then v_hours.max_daily_hours_school_day else v_hours.max_daily_hours_nonschool_day end;
    v_weekly_cap := case when v_school_week then v_hours.max_weekly_hours_school_week else v_hours.max_weekly_hours_nonschool_week end;

    if p_teen_id is not null then
      if to_regclass('public.applications') is not null then
        select coalesce(sum(extract(epoch from (j.ends_at - j.starts_at)) / 3600.0), 0)
          into v_existing_day
        from public.applications a
        join public.jobs j on j.id = a.job_id
        where a.teen_id = p_teen_id
          and a.status::text in ('accepted', 'in_progress', 'proof_submitted', 'completed')
          and j.starts_at is not null and j.ends_at is not null
          and (j.starts_at at time zone v_tz)::date = v_local_date
          and (p_job_id is null or j.id <> p_job_id);
        select coalesce(sum(extract(epoch from (j.ends_at - j.starts_at)) / 3600.0), 0)
          into v_existing_week
        from public.applications a
        join public.jobs j on j.id = a.job_id
        where a.teen_id = p_teen_id
          and a.status::text in ('accepted', 'in_progress', 'proof_submitted', 'completed')
          and j.starts_at is not null and j.ends_at is not null
          and (j.starts_at at time zone v_tz)::date
              between (v_local_date - extract(dow from v_local_date)::integer)
                  and (v_local_date - extract(dow from v_local_date)::integer + 6)
          and (p_job_id is null or j.id <> p_job_id);
      elsif to_regclass('public.job_assignments') is not null then
        select coalesce(sum(extract(epoch from (j.ends_at - j.starts_at)) / 3600.0), 0)
          into v_existing_day
        from public.job_assignments ja
        join public.jobs j on j.id = ja.job_id
        where ja.teen_id = p_teen_id
          and j.starts_at is not null and j.ends_at is not null
          and (j.starts_at at time zone v_tz)::date = v_local_date
          and (p_job_id is null or j.id <> p_job_id);
        select coalesce(sum(extract(epoch from (j.ends_at - j.starts_at)) / 3600.0), 0)
          into v_existing_week
        from public.job_assignments ja
        join public.jobs j on j.id = ja.job_id
        where ja.teen_id = p_teen_id
          and j.starts_at is not null and j.ends_at is not null
          and (j.starts_at at time zone v_tz)::date
              between (v_local_date - extract(dow from v_local_date)::integer)
                  and (v_local_date - extract(dow from v_local_date)::integer + 6)
          and (p_job_id is null or j.id <> p_job_id);
      end if;
    end if;

    if v_daily_cap is not null and (v_existing_day + v_duration_hours) > v_daily_cap then
      return jsonb_build_object('eligible', false, 'code', 'daily_hours_exceeded',
        'message', 'This job would go over the daily hour limit for your age.');
    end if;
    if v_weekly_cap is not null and (v_existing_week + v_duration_hours) > v_weekly_cap then
      return jsonb_build_object('eligible', false, 'code', 'weekly_hours_exceeded',
        'message', 'This job would go over the weekly hour limit for your age.');
    end if;

    select * into v_curfew
    from public.youth_work_curfew_rules
    where rule_set_id = v_set.id
      and p_age between min_age and max_age
      and public_safety_mode = v_public_safety
    order by min_age desc
    limit 1;
    if v_curfew.id is null then
      return jsonb_build_object('eligible', false, 'code', 'curfew_rules_unavailable',
        'message', 'Curfew rules are unavailable, so this job cannot be offered.');
    end if;

    v_dow := extract(isodow from v_start_local)::integer; -- 1=Mon .. 7=Sun
    if v_start_time < v_curfew.morning_end or v_end_time <= v_curfew.morning_end then
      return jsonb_build_object('eligible', false, 'code', 'curfew_blocked',
        'message', 'This job falls during curfew hours.');
    end if;
    if p_age < 15 then
      if v_end_time > coalesce(v_curfew.weekday_end, time '23:00')
         or v_start_time >= coalesce(v_curfew.weekday_end, time '23:00') then
        return jsonb_build_object('eligible', false, 'code', 'curfew_blocked',
          'message', 'This job falls during curfew hours.');
      end if;
    else
      -- 15-17: after 11 p.m. Sunday-Thursday; 1-5 a.m. Saturday and Sunday mornings
      -- are already covered by morning_end. Friday/Saturday night uses friday_saturday_end
      -- (standard 1 a.m. next day is represented as overnight; jobs cannot cross midnight).
      if v_dow between 1 and 4 or v_dow = 7 then
        if v_end_time > coalesce(v_curfew.weekday_end, time '23:00')
           or v_start_time >= coalesce(v_curfew.weekday_end, time '23:00') then
          return jsonb_build_object('eligible', false, 'code', 'curfew_blocked',
            'message', 'This job falls during curfew hours.');
        end if;
      elsif v_public_safety and v_dow in (5, 6) then
        if v_end_time > coalesce(v_curfew.friday_saturday_end, time '23:00')
           or v_start_time >= coalesce(v_curfew.friday_saturday_end, time '23:00') then
          return jsonb_build_object('eligible', false, 'code', 'curfew_blocked',
            'message', 'This job falls during the temporary public-safety curfew hours.');
        end if;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'eligible', true,
    'code', 'eligible',
    'message', 'You can apply to this job.',
    'age_band', v_band,
    'rule_set_version', v_set.version_label,
    'review_status', v_set.review_status
  );
end;
$$;

create or replace function private.evaluate_teen_job_eligibility(
  p_teen_id uuid,
  p_job_id uuid,
  p_now timestamptz default now()
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_profile public.profiles%rowtype;
  v_job public.jobs%rowtype;
  v_dob date;
  v_age integer;
  v_minutes integer;
begin
  if p_teen_id is null then
    return jsonb_build_object('eligible', false, 'code', 'authentication_required',
      'message', 'Sign in to continue.');
  end if;
  select * into v_profile from public.profiles where id = p_teen_id;
  if not found then
    return jsonb_build_object('eligible', false, 'code', 'unknown_age',
      'message', 'Age is required before this job can be shown or accepted.');
  end if;
  -- Key controls to date of birth, not role. An under-18 Adult account
  -- must not bypass youth work rules.
  v_dob := private.youth_profile_dob(v_profile);
  if v_dob is null then
    return jsonb_build_object('eligible', false, 'code', 'unknown_age',
      'message', 'Age is required before this job can be shown or accepted.');
  end if;
  v_age := extract(year from age((p_now at time zone 'America/Indiana/Indianapolis')::date, v_dob))::integer;
  if v_age >= 18 then
    return jsonb_build_object('eligible', true, 'code', 'eligible',
      'message', 'Adult-age accounts are outside youth work-hour rules.');
  end if;
  select * into v_job from public.jobs where id = p_job_id;
  if not found then
    return jsonb_build_object('eligible', false, 'code', 'job_not_available',
      'message', 'This job is not accepting applications.');
  end if;
  v_minutes := coalesce(
    nullif(to_jsonb(v_job)->>'estimated_duration_minutes', '')::integer,
    nullif(to_jsonb(v_job)->>'estimated_minutes', '')::integer
  );
  return private.evaluate_youth_work_rules(
    v_age,
    v_job.category,
    v_job.title,
    v_job.summary,
    v_job.description,
    v_job.starts_at,
    v_job.ends_at,
    v_minutes,
    p_teen_id,
    p_job_id,
    p_now
  );
end;
$$;

create or replace function public.evaluate_teen_job_eligibility(p_job_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    return jsonb_build_object('eligible', false, 'code', 'authentication_required',
      'message', 'Sign in to continue.');
  end if;
  return private.evaluate_teen_job_eligibility(auth.uid(), p_job_id, now());
end;
$$;

revoke all on function public.evaluate_teen_job_eligibility(uuid) from public, anon;
grant execute on function public.evaluate_teen_job_eligibility(uuid) to authenticated, service_role;

create or replace function private.enforce_teen_job_eligibility()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_teen uuid;
  v_job uuid;
  v_result jsonb;
begin
  v_job := new.job_id;
  if tg_table_name = 'applications' then
    v_teen := new.teen_id;
  elsif tg_table_name = 'job_applications' then
    v_teen := new.applicant_id;
  elsif tg_table_name = 'job_assignments' then
    v_teen := coalesce(
      nullif(to_jsonb(new)->>'teen_id', '')::uuid,
      nullif(to_jsonb(new)->>'applicant_id', '')::uuid
    );
  end if;
  if v_teen is null or v_job is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and tg_table_name in ('applications', 'job_applications') then
    if new.status::text not in ('accepted', 'in_progress', 'submitted', 'adult_review', 'guardian_pending', 'viewed', 'shortlisted') then
      return new;
    end if;
  end if;
  v_result := private.evaluate_teen_job_eligibility(v_teen, v_job, now());
  if coalesce((v_result->>'eligible')::boolean, false) is not true then
    raise exception '%', coalesce(v_result->>'message', 'This job is not available for your age or schedule.');
  end if;
  return new;
end;
$$;

do $trg$
begin
  if to_regclass('public.applications') is not null then
    drop trigger if exists applications_teen_youth_eligibility on public.applications;
    create trigger applications_teen_youth_eligibility
      before insert or update of status, job_id, teen_id on public.applications
      for each row execute procedure private.enforce_teen_job_eligibility();
  end if;
  if to_regclass('public.job_applications') is not null then
    drop trigger if exists job_applications_teen_youth_eligibility on public.job_applications;
    create trigger job_applications_teen_youth_eligibility
      before insert or update of status, job_id, applicant_id on public.job_applications
      for each row execute procedure private.enforce_teen_job_eligibility();
  end if;
  if to_regclass('public.job_assignments') is not null then
    drop trigger if exists job_assignments_teen_youth_eligibility on public.job_assignments;
    create trigger job_assignments_teen_youth_eligibility
      before insert on public.job_assignments
      for each row execute procedure private.enforce_teen_job_eligibility();
  end if;
end;
$trg$;

-- Seed Indianapolis / Indiana conservative draft rule set.
insert into public.jurisdiction_safety_policies (
  country_code, region_code, locality_code, prohibited_categories,
  policy_status, enabled, enforcement_enabled, review_status,
  timezone_name, rule_set_version, public_safety_curfew_enabled,
  counsel_review_required
)
select
  'US', 'IN', 'indianapolis',
  array[
    'dangerous_heights', 'firearms_weapons', 'hazardous_chemicals',
    'adult_entertainment', 'sexual_services', 'illegal_activity',
    'alcohol_drug_handling', 'private_overnight_work', 'high_risk_machinery',
    'hazardous_construction', 'unsafe_driving', 'nudity_intimate_care'
  ],
  'draft_attorney_review', false, true, 'draft_attorney_review',
  'America/Indiana/Indianapolis', 'indy-youth-work-2026-12-30-draft-1', false, true
where not exists (
  select 1 from public.jurisdiction_safety_policies
  where country_code = 'US' and region_code = 'IN'
    and coalesce(locality_code, '') = 'indianapolis'
    and rule_set_version = 'indy-youth-work-2026-12-30-draft-1'
);

insert into public.youth_work_rule_sets (
  version_label, jurisdiction_policy_id, review_status, enforcement_enabled, notes
)
select
  'indy-youth-work-2026-12-30-draft-1',
  policy.id,
  'draft_attorney_review',
  true,
  'Conservative engineering defaults for Indianapolis launch. Unapproved. Age-13 allow-list is limited to household cleaning and organizing pending counsel mapping. IC 22-2-18.1; 29 CFR 570; Indianapolis Rev. Code ch. 381.'
from public.jurisdiction_safety_policies policy
where policy.rule_set_version = 'indy-youth-work-2026-12-30-draft-1'
on conflict (version_label) do nothing;

-- Category matrix. Unknown categories have no row and are denied.
with rs as (
  select id from public.youth_work_rule_sets where version_label = 'indy-youth-work-2026-12-30-draft-1'
), cats(age_band, category_key, decision, counsel_flag) as (
  values
    ('13', 'cleaning', 'allow', 'age13_household_mapping'),
    ('13', 'organization', 'allow', 'age13_household_mapping'),
    ('13', 'lawn care', 'deny', 'age13_household_mapping'),
    ('13', 'dog walking', 'deny', 'age13_household_mapping'),
    ('13', 'pet care', 'deny', 'age13_household_mapping'),
    ('13', 'snow removal', 'deny', 'age13_household_mapping'),
    ('13', 'trash and recycling', 'deny', null),
    ('13', 'moving/light lifting', 'deny', null),
    ('13', 'tutoring', 'deny', 'age13_household_mapping'),
    ('13', 'technology help', 'deny', 'age13_household_mapping'),
    ('13', 'errands', 'deny', null),
    ('13', 'event setup', 'deny', null),
    ('13', 'car washing', 'deny', null),
    ('13', 'painting/light maintenance', 'deny', null),
    ('13', 'delivery where legally appropriate', 'deny', null),
    ('13', 'other safe local work', 'deny', null),
    ('14_15', 'cleaning', 'allow', null),
    ('14_15', 'organization', 'allow', null),
    ('14_15', 'lawn care', 'allow', null),
    ('14_15', 'dog walking', 'deny', 'unlisted_occupation'),
    ('14_15', 'pet care', 'deny', 'unlisted_occupation'),
    ('14_15', 'snow removal', 'allow', null),
    ('14_15', 'trash and recycling', 'allow', null),
    ('14_15', 'moving/light lifting', 'allow', null),
    ('14_15', 'tutoring', 'allow', null),
    ('14_15', 'technology help', 'allow', null),
    ('14_15', 'errands', 'allow', null),
    ('14_15', 'event setup', 'allow', null),
    ('14_15', 'car washing', 'allow', null),
    ('14_15', 'painting/light maintenance', 'deny', null),
    ('14_15', 'delivery where legally appropriate', 'deny', null),
    ('14_15', 'other safe local work', 'deny', null),
    ('16_17', 'cleaning', 'allow', null),
    ('16_17', 'organization', 'allow', null),
    ('16_17', 'lawn care', 'allow', null),
    ('16_17', 'dog walking', 'allow', null),
    ('16_17', 'pet care', 'allow', null),
    ('16_17', 'snow removal', 'allow', null),
    ('16_17', 'trash and recycling', 'allow', null),
    ('16_17', 'moving/light lifting', 'allow', null),
    ('16_17', 'tutoring', 'allow', null),
    ('16_17', 'technology help', 'allow', null),
    ('16_17', 'errands', 'allow', null),
    ('16_17', 'event setup', 'allow', null),
    ('16_17', 'car washing', 'allow', null),
    ('16_17', 'painting/light maintenance', 'allow', null),
    ('16_17', 'delivery where legally appropriate', 'deny', null),
    ('16_17', 'other safe local work', 'deny', null)
)
insert into public.youth_work_category_rules (rule_set_id, age_band, category_key, decision, counsel_flag)
select rs.id, cats.age_band, cats.category_key, cats.decision, cats.counsel_flag
from rs, cats
on conflict (rule_set_id, age_band, category_key) do nothing;

insert into public.youth_work_hour_rules (
  rule_set_id, age_band,
  max_daily_hours_school_day, max_daily_hours_nonschool_day,
  max_weekly_hours_school_week, max_weekly_hours_nonschool_week,
  earliest_start, latest_end, summer_latest_end,
  school_hours_prohibited, require_schedule
)
select rs.id, bands.age_band, bands.d_school, bands.d_nonschool, bands.w_school, bands.w_nonschool,
       bands.earliest, bands.latest, bands.summer_latest, bands.school_block, true
from public.youth_work_rule_sets rs
cross join (values
  ('13', 3.0, 8.0, 18.0, 40.0, time '07:00', time '19:00', time '21:00', true),
  ('14_15', 3.0, 8.0, 18.0, 40.0, time '07:00', time '19:00', time '21:00', true),
  ('16_17', null, null, null, null, null, null, null, false)
) as bands(age_band, d_school, d_nonschool, w_school, w_nonschool, earliest, latest, summer_latest, school_block)
where rs.version_label = 'indy-youth-work-2026-12-30-draft-1'
on conflict (rule_set_id, age_band) do nothing;

insert into public.youth_work_curfew_rules (
  rule_set_id, min_age, max_age, public_safety_mode,
  weekday_end, friday_saturday_end, weekend_morning_end, morning_end
)
select rs.id, c.min_age, c.max_age, c.public_safety_mode, c.weekday_end, c.friday_saturday_end, c.weekend_morning_end, time '05:00'
from public.youth_work_rule_sets rs
cross join (values
  (13, 14, false, time '23:00', time '23:00', time '05:00'),
  (13, 14, true,  time '21:00', time '21:00', time '05:00'),
  (15, 17, false, time '23:00', time '23:59', time '05:00'),
  (15, 16, true,  time '21:00', time '23:00', time '05:00'),
  (17, 17, true,  time '23:00', time '23:59', time '05:00')
) as c(min_age, max_age, public_safety_mode, weekday_end, friday_saturday_end, weekend_morning_end)
where rs.version_label = 'indy-youth-work-2026-12-30-draft-1'
on conflict (rule_set_id, min_age, max_age, public_safety_mode) do nothing;

insert into public.youth_work_hazard_terms (rule_set_id, term, applies_to_age_bands)
select rs.id, t.term, t.bands
from public.youth_work_rule_sets rs
cross join (values
  ('roof', array['13','14_15','16_17']),
  ('firearm', array['13','14_15','16_17']),
  ('chainsaw', array['13','14_15','16_17']),
  ('ladder', array['13','14_15','16_17']),
  ('demolition', array['13','14_15','16_17']),
  ('excavation', array['13','14_15','16_17']),
  ('meat slicer', array['13','14_15','16_17']),
  ('overnight', array['13','14_15','16_17']),
  ('alcohol', array['13','14_15','16_17']),
  ('cannabis', array['13','14_15','16_17']),
  ('weapon', array['13','14_15','16_17']),
  ('power mower', array['13','14_15']),
  ('riding mower', array['13','14_15','16_17']),
  ('lawn mower', array['13','14_15']),
  ('trimmer', array['13','14_15']),
  ('edger', array['13','14_15']),
  ('leaf blower', array['13','14_15']),
  ('snow blower', array['13','14_15']),
  ('drive', array['13','14_15','16_17']),
  ('driving', array['13','14_15','16_17']),
  ('motor vehicle', array['13','14_15','16_17']),
  ('delivery', array['13','14_15','16_17'])
) as t(term, bands)
where rs.version_label = 'indy-youth-work-2026-12-30-draft-1'
on conflict (rule_set_id, term) do nothing;

create or replace function public.get_published_legal_document(p_document_key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_key text := lower(btrim(coalesce(p_document_key, '')));
  v_keys text[];
  v_row record;
begin
  v_keys := case v_key
    when 'terms' then array['master_terms_of_service', 'terms_of_service', 'mort_terms_of_service', 'mort_terms_of_use']
    when 'privacy' then array['privacy_policy', 'mort_privacy_policy']
    when 'community-rules' then array['community_guidelines', 'mort_community_guidelines', 'mort_community_and_safety_rules']
    when 'teen-safety' then array['safety_rules', 'mort_safety_rules']
    else array[v_key]
  end;

  select document.document_key, document.title, version.version_label,
         version.content_hash, version.content_markdown, version.effective_at,
         version.publication_status
    into v_row
  from public.legal_documents document
  join public.legal_document_versions version on version.document_id = document.id
  where document.document_key = any(v_keys)
    and document.publication_status = 'published'
    and version.publication_status = 'published'
    and version.effective_at is not null
    and version.effective_at <= now()
    and char_length(coalesce(version.content_markdown, '')) > 0
  order by version.effective_at desc, version.created_at desc
  limit 1;

  if v_row.document_key is null then
    return jsonb_build_object(
      'ok', false,
      'code', 'published_legal_document_unavailable',
      'message', 'The published document is not available.'
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'document_key', v_row.document_key,
    'title', v_row.title,
    'version_label', v_row.version_label,
    'content_hash', v_row.content_hash,
    'content_markdown', v_row.content_markdown,
    'effective_at', v_row.effective_at,
    'publication_status', v_row.publication_status
  );
end;
$$;

revoke all on function public.get_published_legal_document(text) from public;
grant execute on function public.get_published_legal_document(text) to anon, authenticated, service_role;


CREATE OR REPLACE FUNCTION public.list_open_jobs_page(p_keyword text DEFAULT ''::text, p_category text DEFAULT NULL::text, p_minimum_pay_cents integer DEFAULT NULL::integer, p_payment_type text DEFAULT NULL::text, p_schedule_type text DEFAULT NULL::text, p_verification_requirement text DEFAULT NULL::text, p_requires_guardian_approval boolean DEFAULT NULL::boolean, p_work_environment text DEFAULT NULL::text, p_city text DEFAULT NULL::text, p_state text DEFAULT NULL::text, p_transportation_methods text[] DEFAULT NULL::text[], p_sort text DEFAULT 'newest'::text, p_cursor_value text DEFAULT NULL::text, p_cursor_id uuid DEFAULT NULL::uuid, p_limit integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_profile public.profiles%rowtype;
  v_release public.mort_release_control%rowtype;
  v_job record;
  v_items jsonb := '[]'::jsonb;
  v_cursor jsonb;
  v_has_more boolean := false;
  v_count integer := 0;
  v_limit integer := greatest(1, least(coalesce(p_limit, 20), 50));
  v_age integer;
  v_cursor_time timestamptz;
  v_cursor_pay numeric;
  v_keyword text := lower(btrim(coalesce(p_keyword, '')));
  v_category text := nullif(lower(replace(btrim(coalesce(p_category, '')), ' ', '_')), '');
begin
  p_sort := coalesce(p_sort, 'newest');
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select * into v_profile from public.profiles where id = auth.uid();
  if not found or v_profile.role <> 'teen'::public.mort_role or v_profile.account_status <> 'active' then
    return jsonb_build_object('ok', false, 'code', 'active_teen_account_required');
  end if;
  select * into v_release from public.mort_release_control where is_primary;
  if not found or v_release.maintenance_mode then
    return jsonb_build_object('ok', false, 'code', 'maintenance_mode_active');
  end if;
  if not v_release.public_marketplace_enabled then
    return jsonb_build_object('ok', false, 'code', 'public_marketplace_disabled');
  end if;
  if coalesce(p_sort, 'newest') not in ('newest', 'highest_pay', 'soonest_start') then
    return jsonb_build_object('ok', false, 'code', 'invalid_job_sort');
  end if;
  if p_cursor_value is not null and p_cursor_id is not null then
    if p_sort in ('newest', 'soonest_start') then
      begin
        v_cursor_time := p_cursor_value::timestamptz;
      exception when others then
        return jsonb_build_object('ok', false, 'code', 'invalid_job_cursor');
      end;
    else
      begin
        v_cursor_pay := p_cursor_value::numeric;
      exception when others then
        return jsonb_build_object('ok', false, 'code', 'invalid_job_cursor');
      end;
    end if;
  end if;
  if v_profile.date_of_birth is not null then
    v_age := extract(year from age(current_date, v_profile.date_of_birth))::integer;
  end if;

  for v_job in
    select j.*,
      p.display_name as poster_display_name,
      p.avatar_path as poster_avatar_path,
      case when exists (
        select 1 from public.verification_cases vc
        where vc.user_id = p.id and vc.verification_type = 'identity'
          and vc.status = 'verified'::public.mort_verification_status
          and (vc.expires_at is null or vc.expires_at > now())
      ) then 'approved' else 'pending' end as poster_verification_status,
      coalesce(j.published_at, j.created_at) as feed_published_at,
      coalesce(j.starts_at, 'infinity'::timestamptz) as feed_start_at
    from public.jobs j
    join public.profiles p on p.id = j.poster_id
    where p.account_status = 'active'
      and private.has_valid_identity_verification(p.id)
      and j.status = 'open'::public.mort_job_status
      and j.safety_review_status = 'approved'
      and j.applications_open
      and (j.expires_at is null or j.expires_at > now())
      and (v_age is not null and j.age_min <= v_age and j.age_max >= v_age)
      and coalesce((private.evaluate_teen_job_eligibility(auth.uid(), j.id, now())->>'eligible')::boolean, false)
      and (v_keyword = '' or lower(j.title || ' ' || j.description || ' ' || coalesce(j.summary, '')) like '%' || v_keyword || '%')
      and (v_category is null or j.category = v_category)
      and (p_minimum_pay_cents is null or round(j.pay_amount * 100)::integer >= p_minimum_pay_cents)
      and (p_payment_type is null or p_payment_type in ('any', '') or j.pay_type = p_payment_type)
      and (p_schedule_type is null or p_schedule_type in ('any', '') or j.schedule_type = p_schedule_type)
      and (p_requires_guardian_approval is null or j.requires_guardian_approval = p_requires_guardian_approval)
      and (p_work_environment is null or p_work_environment in ('any', '') or j.work_environment = p_work_environment)
      and (p_city is null or btrim(p_city) = '' or lower(j.city) = lower(btrim(p_city)))
      and (p_state is null or btrim(p_state) = '' or lower(j.region) = lower(btrim(p_state)))
      and (p_transportation_methods is null or cardinality(p_transportation_methods) = 0
        or j.acceptable_transportation_methods && p_transportation_methods)
      and (p_verification_requirement is null or p_verification_requirement in ('any', '')
        or (p_verification_requirement = 'required' and exists (
          select 1 from public.verification_cases vc
          where vc.user_id = p.id and vc.verification_type = 'identity'
            and vc.status = 'verified'::public.mort_verification_status
            and (vc.expires_at is null or vc.expires_at > now())
        )))
      and (p_cursor_id is null or p_cursor_value is null
        or (p_sort = 'newest' and (
          coalesce(j.published_at, j.created_at) < v_cursor_time
          or (coalesce(j.published_at, j.created_at) = v_cursor_time and j.id > p_cursor_id)
        ))
        or (p_sort = 'soonest_start' and (
          coalesce(j.starts_at, 'infinity'::timestamptz) > v_cursor_time
          or (coalesce(j.starts_at, 'infinity'::timestamptz) = v_cursor_time and j.id > p_cursor_id)
        ))
        or (p_sort = 'highest_pay' and (
          j.pay_amount < v_cursor_pay
          or (j.pay_amount = v_cursor_pay and j.id > p_cursor_id)
        )))
    order by
      case when p_sort = 'newest' then coalesce(j.published_at, j.created_at) end desc nulls last,
      case when p_sort = 'highest_pay' then j.pay_amount end desc nulls last,
      case when p_sort = 'soonest_start' then coalesce(j.starts_at, 'infinity'::timestamptz) end asc nulls last,
      j.id asc
    limit v_limit + 1
  loop
    if v_count >= v_limit then
      v_has_more := true;
      exit;
    end if;
    v_count := v_count + 1;
    v_cursor := jsonb_build_object(
      'value', case p_sort
        when 'highest_pay' then v_job.pay_amount::text
        when 'soonest_start' then v_job.feed_start_at::text
        else v_job.feed_published_at::text
      end,
      'id', v_job.id
    );
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'id', v_job.id,
      'poster_id', v_job.poster_id,
      'title', v_job.title,
      'summary', v_job.summary,
      'description', v_job.description,
      'category', v_job.category,
      'location_text', case when v_job.remote_allowed then 'Remote' else concat_ws(', ', v_job.city, v_job.region) end,
      'city', v_job.city,
      'state', v_job.region,
      'status', v_job.status::text,
      'requires_guardian_approval', v_job.requires_guardian_approval,
      'adult_job_amount_cents', round(v_job.pay_amount * 100)::integer,
      'mort_service_fee_cents', v_job.mort_service_fee_cents,
      'pay_amount_cents', round(v_job.pay_amount * 100)::integer,
      'pay_label', null,
      'starts_at', v_job.starts_at,
      'ends_at', v_job.ends_at,
      'deadline_at', v_job.deadline_at,
      'expires_at', v_job.expires_at,
      'published_at', v_job.published_at,
      'updated_at', v_job.updated_at,
      'profiles', jsonb_build_object(
        'display_name', v_job.poster_display_name,
        'verification_status', v_job.poster_verification_status,
        'avatar_path', v_job.poster_avatar_path
      ),
      'schedule_type', v_job.schedule_type,
      'payment_type', v_job.pay_type,
      'payment_method', v_job.payment_method,
      'payment_timing', v_job.payment_timing,
      'verification_requirement', v_job.verification_requirement,
      'work_environment', v_job.work_environment,
      'location_type', v_job.location_type,
      'experience_level', v_job.experience_level,
      'estimated_duration_minutes', v_job.estimated_duration_minutes,
      'workers_needed', v_job.workers_needed,
      'skills_needed', to_jsonb(v_job.skills_needed),
      'physical_requirements', to_jsonb(v_job.physical_requirements),
      'equipment_provided', v_job.equipment_provided,
      'equipment_worker_brings', v_job.equipment_worker_brings,
      'special_instructions', v_job.special_instructions,
      'safety_notes', v_job.safety_notes,
      'proof_expected', v_job.proof_expected,
      'adult_supervision_present', v_job.adult_supervision_present,
      'tip_allowed', v_job.tip_allowed,
      'applications_open', v_job.applications_open,
      'is_test', false,
      'recurring', v_job.recurring,
      'recurrence_rule', v_job.recurrence_rule,
      'timezone', v_job.timezone,
      'urgency', v_job.urgency,
      'neighborhood', null,
      'zip_code', null,
      'travel_radius_miles', null,
      'acceptable_transportation_methods', to_jsonb(v_job.acceptable_transportation_methods),
      'transportation_considerations', null,
      'teen_min_age', v_job.age_min,
      'teen_max_age', v_job.age_max,
      'distance_status', 'unavailable',
      'transportation_match', null,
      'match_explanation', null,
      'quick_accept_eligible', v_job.quick_accept_eligible
    ));
  end loop;

  return jsonb_build_object(
    'ok', true,
    'items', v_items,
    'has_more', v_has_more,
    'next_cursor', case when v_has_more then v_cursor else null end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_job_application_eligibility(p_job_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_profile public.profiles%rowtype;
  v_job public.jobs%rowtype;
  v_release public.mort_release_control%rowtype;
  v_age integer;
  v_now timestamptz;
  v_guardian_linked boolean;
  v_poster_active boolean := false;
  v_profile_found boolean := false;
  v_job_found boolean := false;
  v_release_found boolean := false;
  v_code text := 'eligible';
  v_message text := 'You can apply to this job.';
begin
  if auth.uid() is null then
    return jsonb_build_object('eligible', false, 'code', 'authentication_required', 'message', 'Sign in to apply.', 'guardian_required_for_this_job', false, 'guardian_linked', false);
  end if;
  select * into v_profile from public.profiles profile where profile.id = auth.uid() for share;
  v_profile_found := found;
  select * into v_job from public.jobs job where job.id = p_job_id for share;
  v_job_found := found;
  if v_job_found then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(
        least(auth.uid(), v_job.poster_id)::text || ':' || greatest(auth.uid(), v_job.poster_id)::text,
        0
      )
    );
    select (poster.account_status = 'active') into v_poster_active
    from public.profiles poster
    where poster.id = v_job.poster_id
    for share;
    v_poster_active := coalesce(v_poster_active, false);
  end if;
  select * into v_release from public.mort_release_control release where release.is_primary for share;
  v_release_found := found;
  perform gl.id
  from public.guardian_links gl
  join public.profiles guardian_profile on guardian_profile.id = gl.guardian_user_id
  join auth.users guardian_auth on guardian_auth.id = gl.guardian_user_id
  where gl.teen_user_id = auth.uid()
    and gl.status = 'active'
    and gl.teen_consent_at is not null
    and gl.guardian_consent_at is not null
    and guardian_profile.role = 'guardian'::public.mort_role
    and guardian_profile.account_status = 'active'
    and guardian_profile.date_of_birth is not null
    and guardian_auth.email_confirmed_at is not null
  for share of gl, guardian_profile, guardian_auth;
  perform verification.id
  from public.verification_cases verification
  where verification.user_id = auth.uid()
    and verification.verification_type = 'age'
    and verification.status = 'verified'::public.mort_verification_status
  for share;
  v_now := clock_timestamp();
  select exists (
    select 1
    from public.guardian_links gl
    join public.profiles guardian_profile on guardian_profile.id = gl.guardian_user_id
    join auth.users guardian_auth on guardian_auth.id = gl.guardian_user_id
    where gl.teen_user_id = auth.uid()
      and gl.status = 'active'
      and gl.teen_consent_at is not null
      and gl.guardian_consent_at is not null
      and guardian_profile.role = 'guardian'::public.mort_role
      and guardian_profile.account_status = 'active'
      and guardian_profile.date_of_birth is not null
      and extract(year from age(v_now::date, guardian_profile.date_of_birth)) >= 18
      and guardian_auth.email_confirmed_at is not null
  ) into v_guardian_linked;
  v_guardian_linked := coalesce(v_guardian_linked, false);
  if not v_profile_found or v_profile.role <> 'teen'::public.mort_role or v_profile.account_status <> 'active' then
    v_code := 'active_teen_account_required'; v_message := 'An active teen account is required.';
  elsif not v_release_found or v_release.maintenance_mode then
    v_code := 'maintenance_mode_active'; v_message := 'The marketplace is temporarily unavailable.';
  elsif not v_release.public_marketplace_enabled then
    v_code := 'public_marketplace_disabled'; v_message := 'The marketplace is not accepting public applications yet.';
  elsif not v_job_found or v_job.status <> 'open'::public.mort_job_status or v_job.safety_review_status <> 'approved' or not v_job.applications_open or (v_job.expires_at is not null and v_job.expires_at <= v_now) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif not v_poster_active then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif not private.has_valid_identity_verification(v_job.poster_id) then
    v_code := 'job_not_available'; v_message := 'This job is not accepting applications.';
  elsif exists (
    select 1 from public.job_applications application
    where application.job_id = p_job_id
      and application.applicant_id = auth.uid()
      and application.status not in ('withdrawn'::public.mort_application_status, 'rejected'::public.mort_application_status, 'cancelled'::public.mort_application_status)
  ) then
    v_code := 'application_already_exists'; v_message := 'You already have an application for this job.';
  elsif v_profile.date_of_birth is null then
    v_code := 'date_of_birth_required'; v_message := 'Complete age verification before applying.';
  else
    v_age := extract(year from age(v_now::date, v_profile.date_of_birth))::integer;
    if v_age < v_job.age_min or v_age > v_job.age_max then
      v_code := 'applicant_age_not_allowed'; v_message := 'Your age does not match this job’s requirements.';
    elsif not exists (
      select 1 from public.verification_cases vc
      where vc.user_id = auth.uid() and vc.verification_type = 'age'
        and vc.status = 'verified'::public.mort_verification_status
        and (vc.expires_at is null or vc.expires_at > v_now)
    ) then
      v_code := 'age_verification_required'; v_message := 'Complete age verification before applying.';
    elsif v_job.requires_guardian_approval and not v_guardian_linked then
      v_code := 'guardian_approval_required'; v_message := 'Link a guardian before applying to this job.';
    elsif exists (
      select 1 from public.user_blocks b
      where (b.blocker_id = auth.uid() and b.blocked_id = v_job.poster_id)
        or (b.blocker_id = v_job.poster_id and b.blocked_id = auth.uid())
    ) then
      v_code := 'interaction_unavailable'; v_message := 'This interaction is unavailable.';
    end if;
  end if;
  if v_code = 'eligible' then
    declare
      v_youth jsonb;
    begin
      v_youth := private.evaluate_teen_job_eligibility(auth.uid(), p_job_id, now());
      if coalesce((v_youth->>'eligible')::boolean, false) is not true then
        v_code := coalesce(v_youth->>'code', 'youth_work_not_allowed');
        v_message := coalesce(v_youth->>'message', 'This job is not available for your age or schedule.');
      end if;
    end;
  end if;
  return jsonb_build_object(
    'eligible', v_code = 'eligible', 'code', v_code, 'message', v_message,
    'guardian_required_for_this_job', coalesce(v_job.requires_guardian_approval, false),
    'guardian_linked', v_guardian_linked,
    'verification_requirement', coalesce(v_job.verification_requirement, 'none'),
    'schedule_type', coalesce(v_job.schedule_type, 'flexible')
  );
end;
$function$;
