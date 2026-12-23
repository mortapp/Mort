-- Rollback-only catalog checks for the pending production stabilization migration.
-- Run only on a disposable replica after applying
-- 20261223181000_backend_authorization_stabilization.sql.

begin;

do $test$
declare
  v_anon_exec boolean;
  v_rls boolean;
begin
  if to_regprocedure('private.is_eligible_guardian_of(uuid,uuid)') is null then
    raise exception 'missing private.is_eligible_guardian_of';
  end if;
  if to_regprocedure('private.teen_blocked_pending_guardian(uuid)') is null then
    raise exception 'missing private.teen_blocked_pending_guardian';
  end if;

  if to_regprocedure('private.is_guardian_paused(uuid)') is not null then
    select has_function_privilege('anon', 'private.is_guardian_paused(uuid)', 'execute')
      into v_anon_exec;
    if v_anon_exec then
      raise exception 'anon can execute private.is_guardian_paused';
    end if;
    if to_regprocedure('private.is_fully_consented_guardian(uuid)') is not null
       and not has_function_privilege('authenticated', 'private.is_fully_consented_guardian(uuid)', 'execute') then
      raise exception 'authenticated cannot execute guardian RLS probe';
    end if;
    if has_function_privilege('anon', 'private.is_fully_consented_guardian(uuid)', 'execute') then
      raise exception 'anon can execute private.is_fully_consented_guardian';
    end if;
  end if;

  if to_regclass('public.team_hustles') is not null then
    select relrowsecurity into v_rls
    from pg_class
    where oid = 'public.team_hustles'::regclass;
    if not v_rls then
      raise exception 'team_hustles RLS is not enabled';
    end if;
    if has_table_privilege('anon', 'public.team_hustles', 'select') then
      raise exception 'anon can select team_hustles';
    end if;
  end if;
end
$test$;

rollback;
