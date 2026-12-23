begin;

-- Keep the public receipt endpoint callable without authentication, but move
-- SECURITY DEFINER work into a schema that is not exposed by PostgREST.
create schema if not exists receipt_api;
revoke all on schema receipt_api from public;
grant usage on schema receipt_api to anon, authenticated;

create or replace function receipt_api.get_account_deletion_receipt_status_internal(
  p_receipt text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_status text;
begin
  if p_receipt is null
    or length(p_receipt) <> 64
    or p_receipt !~ '^[0-9a-f]{64}$'
  then
    return null;
  end if;

  select r.status
    into v_status
    from public.account_deletion_requests r
   where r.receipt_hash = extensions.digest(p_receipt, 'sha256')
     and r.receipt_expires_at > now();

  if v_status is null then
    return null;
  end if;

  return jsonb_build_object('status', v_status);
end;
$function$;

revoke all on function receipt_api.get_account_deletion_receipt_status_internal(text)
  from public, anon, authenticated;
grant execute on function receipt_api.get_account_deletion_receipt_status_internal(text)
  to anon, authenticated;

create or replace function public.get_account_deletion_receipt_status(p_receipt text)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select receipt_api.get_account_deletion_receipt_status_internal(p_receipt);
$function$;

revoke all on function public.get_account_deletion_receipt_status(text)
  from public;
grant execute on function public.get_account_deletion_receipt_status(text)
  to anon, authenticated;

comment on schema receipt_api is
  'Non-PostgREST schema for narrowly scoped receipt lookup internals. Do not add this schema to exposed API schemas.';

commit;
