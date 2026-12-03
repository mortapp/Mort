-- Reconcile the staff-role helper to the deployed production schema.
-- public.profiles has account_status but does not have blocked_until.
-- Suspended/closed staff are denied by account_status; do not invent a second
-- restriction field in this migration.
--
-- IMPORTANT: authenticated EXECUTE is required because current production RLS
-- and Storage policies call this helper directly. The helper is intentionally
-- SECURITY DEFINER but only tests the caller's own auth.uid() and role rows.
create or replace function private.has_staff_role(required_roles public.mort_role[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from private.user_roles ur
    join public.profiles profile on profile.id = ur.user_id
    where (select auth.uid()) is not null
      and ur.user_id = (select auth.uid())
      and ur.role::text = any(required_roles::text[])
      and profile.account_status = 'active'
  );
$$;

revoke all on function private.has_staff_role(public.mort_role[]) from public, anon;
grant execute on function private.has_staff_role(public.mort_role[]) to authenticated;
