-- Repair the applied 2026-12-03 staff-helper ACL without changing its
-- caller-bound SECURITY DEFINER implementation. Twenty-one production RLS
-- policies reference this helper; authenticated execution is required for
-- those policy expressions to evaluate. Anonymous access remains denied.
begin;

revoke all on function private.has_staff_role(public.mort_role[])
  from public, anon;
grant execute on function private.has_staff_role(public.mort_role[])
  to authenticated;

comment on function private.has_staff_role(public.mort_role[]) is
  'Caller-bound active-and-unblocked staff role check. Authenticated EXECUTE is required by RLS policy expressions; anon remains denied.';

commit;
