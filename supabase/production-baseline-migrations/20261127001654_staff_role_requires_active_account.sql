-- Staff privileges must not survive suspension. Ported from QA's private.has_staff_role.
-- Before: any user with a private.user_roles row kept staff powers even when suspended
-- (including a staff member who requested account deletion and was auto-suspended).
-- After: the staff member's profile must also be account_status = 'active'.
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
    join public.profiles p on p.id = ur.user_id
    where ur.user_id = (select auth.uid())
      and ur.role = any(required_roles)
      and p.account_status = 'active'
  );
$$;
