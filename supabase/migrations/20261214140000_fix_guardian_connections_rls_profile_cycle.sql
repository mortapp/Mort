-- Break the RLS dependency cycle between profiles and Guardian Mode.
--
-- profiles_select_visible reads guardian_connections. The participant policies
-- on guardian_connections, guardian_preferences and safety_pings previously
-- read public.profiles inline to validate the guardian. That creates a
-- profiles -> guardian_connections -> profiles recursion for authenticated
-- teen reads after a guardian invite is accepted.
--
-- Keep the same active-adult-guardian predicate behind a private,
-- caller-scoped SECURITY DEFINER helper. It returns only a boolean about
-- auth.uid(); it does not return profile data or accept an arbitrary user ID.

create or replace function private.is_current_active_adult_guardian()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles profile
    where profile.id = (select auth.uid())
      and profile.role::text = 'guardian'
      and profile.account_status::text = 'active'
      and profile.date_of_birth is not null
      and extract(year from age(current_date, profile.date_of_birth)) >= 18
  );
$function$;

revoke all on function private.is_current_active_adult_guardian()
  from public, anon;
grant execute on function private.is_current_active_adult_guardian()
  to authenticated, service_role;

-- Replace the participant SELECT policy on the physical production table or
-- the clean-chain guardian_connections compatibility view's backing table.
do $guardian_link_policy$
declare
  link_kind "char";
  connection_kind "char";
begin
  select relkind into link_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if link_kind in ('r', 'p') then
    execute 'drop policy if exists guardian_links_select_participants_or_staff on public.guardian_links';
    execute $policy$
      create policy guardian_links_select_participants_or_staff
      on public.guardian_links
      for select to authenticated
      using (
        teen_user_id = (select auth.uid())
        or (
          guardian_user_id = (select auth.uid())
          and private.is_current_active_adult_guardian()
        )
        or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
      )
    $policy$;
  elsif link_kind = 'v' then
    select relkind into connection_kind
    from pg_class
    where oid = to_regclass('public.guardian_connections');

    if connection_kind not in ('r', 'p') then
      raise exception 'guardian_links_view_base_table_required';
    end if;

    execute 'drop policy if exists guardian_connections_select_participants_or_staff on public.guardian_connections';
    execute $policy$
      create policy guardian_connections_select_participants_or_staff
      on public.guardian_connections
      for select to authenticated
      using (
        teen_id = (select auth.uid())
        or (
          guardian_id = (select auth.uid())
          and private.is_current_active_adult_guardian()
        )
        or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
      )
    $policy$;
  else
    raise exception 'guardian_links_relation_missing_or_unsupported';
  end if;
end
$guardian_link_policy$;

-- Guardian Mode preferences are visible only to the teen participant or the
-- verified adult guardian on the active, mutually-consented relationship.
drop policy if exists guardian_preferences_select_participants on public.guardian_preferences;
create policy guardian_preferences_select_participants
on public.guardian_preferences
for select to authenticated
using (
  exists (
    select 1
    from public.guardian_links link
    where link.id = guardian_preferences.link_id
      and link.status = 'active'
      and nullif(to_jsonb(link)->>'teen_consent_at', '') is not null
      and nullif(to_jsonb(link)->>'guardian_consent_at', '') is not null
      and (
        coalesce(
          nullif(to_jsonb(link)->>'teen_user_id', ''),
          nullif(to_jsonb(link)->>'teen_id', '')
        )::uuid = (select auth.uid())
        or (
          coalesce(
            nullif(to_jsonb(link)->>'guardian_user_id', ''),
            nullif(to_jsonb(link)->>'guardian_id', '')
          )::uuid = (select auth.uid())
          and private.is_current_active_adult_guardian()
        )
      )
  )
);

-- Safety pings use the same participant boundary without directly selecting
-- profiles from a policy that is reached through profiles visibility.
drop policy if exists safety_pings_select_authorized_parties on public.safety_pings;
create policy safety_pings_select_authorized_parties
on public.safety_pings
for select to authenticated
using (
  teen_id = (select auth.uid())
  or (
    private.is_current_active_adult_guardian()
    and exists (
      select 1
      from public.guardian_links link
      left join public.guardian_preferences preferences
        on preferences.link_id = link.id
      where coalesce(
        nullif(to_jsonb(link)->>'teen_user_id', ''),
        nullif(to_jsonb(link)->>'teen_id', '')
      )::uuid = safety_pings.teen_id
        and coalesce(
          nullif(to_jsonb(link)->>'guardian_user_id', ''),
          nullif(to_jsonb(link)->>'guardian_id', '')
        )::uuid = (select auth.uid())
        and link.status = 'active'
        and nullif(to_jsonb(link)->>'teen_consent_at', '') is not null
        and nullif(to_jsonb(link)->>'guardian_consent_at', '') is not null
        and coalesce(preferences.safety_ping_alerts, true)
    )
  )
  or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
);

