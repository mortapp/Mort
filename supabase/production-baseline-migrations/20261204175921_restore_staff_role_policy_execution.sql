-- RLS policies use this SECURITY DEFINER helper to evaluate staff access.
-- The helper scopes its lookup to auth.uid(), so authenticated callers can
-- evaluate only their own staff role. Keep PUBLIC and anon without execution.
GRANT EXECUTE ON FUNCTION private.has_staff_role(public.mort_role[]) TO authenticated;
