-- Pass 3 production contract repairs for mort-web dashboards.
-- Pending explicit production approval. Do not apply from this branch.
-- Adds a staff-readable reports view over safety_reports and the adult
-- personalized-ad preference store. Does not disable RLS or enable ads.

do $reports$
begin
  if to_regclass('public.safety_reports') is null then
    raise exception 'safety_reports_required';
  end if;
  if to_regclass('public.reports') is not null
     and not exists (
       select 1 from pg_class c
       join pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'public' and c.relname = 'reports' and c.relkind = 'v'
     ) then
    raise exception 'public.reports exists and is not the compatibility view';
  end if;
end
$reports$;

create or replace view public.reports
with (security_invoker = true)
as
select
  report.id,
  report.reporter_id,
  report.reported_user_id as target_user_id,
  report.job_id as target_job_id,
  report.message_id as target_message_id,
  report.category as reason,
  report.description as details,
  case report.status
    when 'investigating' then 'reviewing'
    else report.status
  end as status,
  report.severity,
  report.immediate_danger,
  report.created_at,
  report.updated_at,
  report.resolved_at
from public.safety_reports report;

revoke all on public.reports from public, anon;
grant select on public.reports to authenticated, service_role;

create table if not exists public.user_ad_preferences (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  personalized_ads_allowed boolean not null default false,
  ads_consent_ready boolean not null default false,
  age_restricted_ads boolean not null default true,
  last_prompted_at timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.user_ad_preferences enable row level security;
alter table public.user_ad_preferences force row level security;
revoke all on public.user_ad_preferences from public, anon;
grant select, insert, update on public.user_ad_preferences to authenticated;
grant select, insert, update, delete on public.user_ad_preferences to service_role;

drop policy if exists user_ad_preferences_select_self on public.user_ad_preferences;
create policy user_ad_preferences_select_self
  on public.user_ad_preferences
  for select
  to authenticated
  using (
    user_id = (select auth.uid())
    or private.has_staff_role(array['admin', 'moderator']::public.mort_role[])
  );

drop policy if exists user_ad_preferences_insert_adult_self on public.user_ad_preferences;
create policy user_ad_preferences_insert_adult_self
  on public.user_ad_preferences
  for insert
  to authenticated
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.profiles profile
      where profile.id = (select auth.uid())
        and profile.role = 'adult'::public.mort_role
        and profile.account_status = 'active'
    )
    and age_restricted_ads = false
  );

drop policy if exists user_ad_preferences_update_adult_self on public.user_ad_preferences;
create policy user_ad_preferences_update_adult_self
  on public.user_ad_preferences
  for update
  to authenticated
  using (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.profiles profile
      where profile.id = (select auth.uid())
        and profile.role = 'adult'::public.mort_role
        and profile.account_status = 'active'
    )
  )
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.profiles profile
      where profile.id = (select auth.uid())
        and profile.role = 'adult'::public.mort_role
        and profile.account_status = 'active'
    )
  );
