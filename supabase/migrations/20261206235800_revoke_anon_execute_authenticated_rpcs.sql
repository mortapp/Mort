-- Remove anonymous EXECUTE inherited from historical PUBLIC grants on RPCs
-- whose implementations require an authenticated caller. Keep the deletion
-- receipt lookup anonymous: it is intentionally capability-token based and
-- validates a 256-bit receipt secret before returning minimal status only.

REVOKE ALL ON FUNCTION public.mort_security_self_check()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mort_security_self_check()
  TO authenticated;

REVOKE ALL ON FUNCTION public.open_dispute_v1(uuid, text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.open_dispute_v1(uuid, text, text)
  TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.resolve_dispute_v1(uuid, text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_dispute_v1(uuid, text, text)
  TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.submit_evidence_v1(text, text, bigint, uuid, uuid, text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_evidence_v1(text, text, bigint, uuid, uuid, text, text)
  TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.submit_review_v1(uuid, integer)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_review_v1(uuid, integer)
  TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.submit_role_request_v1(text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_role_request_v1(text)
  TO authenticated, service_role;
