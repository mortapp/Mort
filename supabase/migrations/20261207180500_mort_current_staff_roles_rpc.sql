begin;

-- Expose only the caller's own active staff-role booleans to authenticated
-- clients. Authorization remains authoritative in private.has_staff_role(),
-- which checks auth.uid(), active account state, and blocked_until.
create or replace function public.mort_current_staff_roles_v1()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $function$
  select jsonb_build_object(
    'is_admin',
      coalesce(private.has_staff_role(array['admin']::public.mort_role[]), false),
    'is_moderator',
      coalesce(private.has_staff_role(array['moderator']::public.mort_role[]), false)
  );
$function$;

revoke all on function public.mort_current_staff_roles_v1() from public, anon;
grant execute on function public.mort_current_staff_roles_v1() to authenticated;

comment on function public.mort_current_staff_roles_v1() is
  'Returns only the current authenticated caller''s active admin/moderator flags via private.has_staff_role. Never accepts a target user ID.';

commit;
