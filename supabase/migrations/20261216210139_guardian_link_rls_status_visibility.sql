-- A guardian account must not retain row access to a revoked link. The
-- account-level helper validates who the guardian is, while this policy also
-- binds visibility to the status of the specific relationship row.
do $guardian_link_status_policy$
declare
  v_links_kind "char";
  v_connections_kind "char";
begin
  select relkind into v_links_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if v_links_kind in ('r', 'p') then
    execute 'drop policy if exists guardian_links_select_participants_or_staff on public.guardian_links';
    execute $policy$
      create policy guardian_links_select_participants_or_staff
      on public.guardian_links
      for select to authenticated
      using (
        teen_user_id = (select auth.uid())
        or (
          guardian_user_id = (select auth.uid())
          and status::text in ('invited', 'active')
          and private.is_current_active_adult_guardian()
        )
        or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
      )
    $policy$;
  elsif v_links_kind = 'v' then
    select relkind into v_connections_kind
    from pg_class
    where oid = to_regclass('public.guardian_connections');

    if v_connections_kind not in ('r', 'p') then
      raise exception 'guardian_connections_base_table_required';
    end if;

    execute 'drop policy if exists guardian_connections_select_participants_or_staff on public.guardian_connections';
    execute 'drop policy if exists guardian_connections_select on public.guardian_connections';
    execute $policy$
      create policy guardian_connections_select_participants_or_staff
      on public.guardian_connections
      for select to authenticated
      using (
        teen_id = (select auth.uid())
        or (
          guardian_id = (select auth.uid())
          and status::text in ('invited', 'active')
          and private.is_current_active_adult_guardian()
        )
        or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
      )
    $policy$;
  else
    raise exception 'guardian_links_relation_missing_or_unsupported';
  end if;
end
$guardian_link_status_policy$;
