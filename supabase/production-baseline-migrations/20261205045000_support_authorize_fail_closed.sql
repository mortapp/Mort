-- Fail closed until the canonical support schema exists.
-- Service role is not enough. Missing tables or the chat RPC keep this false,
-- so deployed functions stop at the authorize check and never query a missing relation.
create or replace function public.support_internal_authorize()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce((select auth.role()) = 'service_role', false)
    and to_regclass('public.support_tickets') is not null
    and to_regclass('public.support_ticket_messages') is not null
    and exists (
      select 1
      from pg_proc function
      join pg_namespace namespace on namespace.oid = function.pronamespace
      where namespace.nspname = 'public'
        and function.proname = 'support_begin_chat'
    )
$$;

revoke all on function public.support_internal_authorize() from public, anon, authenticated;
grant execute on function public.support_internal_authorize() to service_role;
