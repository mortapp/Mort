-- Ensure all authenticated message sends use the idempotent safety RPC.
-- The legacy low-level SECURITY DEFINER function performs membership/block checks,
-- but direct callers can bypass the v2 request-id replay protection.

REVOKE INSERT, UPDATE, DELETE ON TABLE public.messages FROM anon, authenticated;
DROP POLICY IF EXISTS messages_insert_member ON public.messages;

-- Production uses mort_send_message; a clean migration replay retains
-- send_safe_message as the underlying legacy SECURITY DEFINER function.
-- Revoke direct client execution for whichever implementation exists.
do $message_send_acl$
declare
  found_legacy boolean := false;
begin
  if to_regprocedure('public.mort_send_message(uuid,text)') is not null then
    execute 'revoke execute on function public.mort_send_message(uuid, text) from public, anon, authenticated';
    execute 'grant execute on function public.mort_send_message(uuid, text) to service_role';
    found_legacy := true;
  end if;

  if to_regprocedure('public.send_safe_message(uuid,text)') is not null then
    execute 'revoke execute on function public.send_safe_message(uuid, text) from public, anon, authenticated';
    execute 'grant execute on function public.send_safe_message(uuid, text) to service_role';
    found_legacy := true;
  end if;

  if not found_legacy then
    raise exception 'safe_message_internal_function_missing';
  end if;
end
$message_send_acl$;

-- send_safe_message_v2 remains the authenticated entry point and, as a postgres-owned
-- SECURITY DEFINER function, can invoke mort_send_message internally.
