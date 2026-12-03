-- Install the exact production active-staff role helper before the
-- 20261101 marketplace/guardian RLS migrations that depend on it.
-- The staff role table is operator-managed and intentionally unseeded.

begin;

create schema if not exists private;

create table if not exists private.user_roles (
  user_id uuid not null,
  role public.mort_role not null,
  granted_by uuid,
  granted_at timestamptz not null default now(),
  constraint user_roles_role_check
    check (role = any (array['admin'::public.mort_role, 'moderator'::public.mort_role]))
);

create or replace function private.current_role()
returns public.mort_role
language sql
stable
security definer
set search_path = ''
as $function$
  select p.role::text::public.mort_role
  from public.profiles p
  where p.id = (select auth.uid());
$function$;

revoke all on function private.current_role() from public, anon, authenticated, service_role;

create or replace function private.is_active_user()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.account_status = 'active'
      and p.role::text in ('teen', 'adult', 'admin', 'moderator')
  );
$function$;

revoke all on table private.user_roles from public, anon, authenticated, service_role;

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
    where ur.user_id = (select auth.uid())
      and ur.role = any(required_roles)
  );
$function$;

revoke all on schema private from public, anon, authenticated, service_role;
revoke all on function private.is_active_user() from public, anon, authenticated, service_role;
revoke all on function private.has_staff_role(public.mort_role[]) from public, anon, authenticated, service_role;
grant usage on schema private to authenticated, service_role;
grant execute on function private.is_active_user() to authenticated;
grant execute on function private.has_staff_role(public.mort_role[]) to authenticated;

comment on function private.has_staff_role(public.mort_role[]) is
  'Returns whether the authenticated caller holds one of the operator-managed staff roles. No client-supplied subject ID is accepted.';

commit;
