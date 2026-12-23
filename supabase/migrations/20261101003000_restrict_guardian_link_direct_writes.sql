-- Guardian relationships must only be created or transitioned by guarded RPCs.
-- Direct client INSERT allowed callers to pre-populate both consent timestamps,
-- then activate a guardian link without the teen completing the invite flow.

REVOKE INSERT, UPDATE, DELETE ON TABLE public.guardian_links FROM anon, authenticated;

-- In the clean migration chain guardian_links is a security-invoker view.
-- Revoke direct writes on its backing table too; the guarded SECURITY DEFINER
-- RPCs remain the only client-facing write path.
do $guardian_write_acl$
declare
  link_kind "char";
begin
  select relkind into link_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if link_kind = 'v' then
    if to_regclass('public.guardian_connections') is null then
      raise exception 'guardian_links_view_base_table_required';
    end if;
    execute 'revoke insert, update, delete on table public.guardian_connections from anon, authenticated';
  end if;
end
$guardian_write_acl$;
DROP POLICY IF EXISTS guardian_links_insert_initiator ON public.guardian_links;

-- Keep SELECT for participants/staff through the existing RLS policy.
-- SECURITY DEFINER RPCs owned by postgres retain the controlled write path:
-- create_guardian_invite_v2, accept_guardian_invite, mort_set_guardian_consent,
-- cancel_guardian_invite, and unlink_guardian.
