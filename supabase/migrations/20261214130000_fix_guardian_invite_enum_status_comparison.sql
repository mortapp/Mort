-- The clean-chain Guardian compatibility view delegates to guardian_connections,
-- whose status column is an enum. The invite acceptance function compares that
-- enum to a text bind parameter in a dynamic active-link probe; PostgreSQL raises
-- 42883 (enum = text). Cast the column to text inside that probe. Production's
-- physical guardian_links function does not contain this compatibility query,
-- so this additive migration is a no-op for that baseline.
--
-- Use pg_get_functiondef so the rest of the reviewed function body, including
-- authentication, adult-guardian eligibility, invite hashing/expiry/email
-- binding, consent, replay protection, and rate limiting, remains unchanged.

do $migration$
declare
  v_function oid := to_regprocedure('public.accept_guardian_invite(text)');
  v_definition text;
  v_legacy_probe text :=
    'select exists (select 1 from %s active_link where %I = $1 and status = $2)';
  v_typed_probe text :=
    'select exists (select 1 from %s active_link where %I = $1 and status::text = $2)';
begin
  if v_function is null then
    raise exception 'accept_guardian_invite_function_missing';
  end if;

  select pg_get_functiondef(v_function) into v_definition;

  if position(v_legacy_probe in v_definition) > 0
     and position(v_typed_probe in v_definition) = 0 then
    execute replace(v_definition, v_legacy_probe, v_typed_probe);
  end if;
end;
$migration$;
