-- Remove anonymous EXECUTE inherited from historical PUBLIC grants on RPCs
-- whose implementations require an authenticated caller. Keep the deletion
-- receipt lookup anonymous: it is intentionally capability-token based and
-- validates a 256-bit receipt secret before returning minimal status only.
--
-- These functions exist only in the production-baseline chain. Skip any that
-- are absent so the generic local chain replays cleanly. Production applied
-- the unconditional form as 20261212143210.
do $migration$
declare
  v_signature text;
begin
  foreach v_signature in array array[
    'public.mort_security_self_check()',
    'public.open_dispute_v1(uuid, text, text)',
    'public.resolve_dispute_v1(uuid, text, text)',
    'public.submit_evidence_v1(text, text, bigint, uuid, uuid, text, text)',
    'public.submit_review_v1(uuid, integer)',
    'public.submit_role_request_v1(text)'
  ] loop
    if to_regprocedure(v_signature) is not null then
      execute format('revoke all on function %s from public, anon', v_signature);
      execute format('grant execute on function %s to authenticated', v_signature);
    end if;
  end loop;
end
$migration$;
