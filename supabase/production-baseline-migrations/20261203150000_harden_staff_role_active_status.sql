-- Require an active, unblocked profile before any staff role can authorize
-- a protected operation. The field is nullable: existing profiles remain
-- unblocked until a moderator applies a temporary restriction.
alter table public.profiles
  add column if not exists blocked_until timestamptz;

comment on column public.profiles.blocked_until is
  'Access is denied while this timestamp is in the future. Null means not time-blocked.';

create or replace function private.has_staff_role(required_roles public.mort_role[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from private.user_roles ur
    join public.profiles profile on profile.id = ur.user_id
    where (select auth.uid()) is not null
      and ur.user_id = (select auth.uid())
      and ur.role = any(required_roles)
      and profile.account_status = 'active'
      and (
        profile.blocked_until is null
        or profile.blocked_until < now()
      )
  );
$function$;

-- This helper is invoked by authenticated RLS and Storage policies. Never
-- expose it to anon or PUBLIC.
revoke all on function private.has_staff_role(public.mort_role[])
  from public, anon, authenticated;
grant execute on function private.has_staff_role(public.mort_role[])
  to authenticated;
