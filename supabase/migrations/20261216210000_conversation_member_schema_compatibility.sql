-- The generic local schema stores conversation membership in
-- conversation_participants; the production schema uses conversation_members.
-- Provide the production name only on clean generic chains. If production's
-- physical table already exists, leave it and its grants entirely unchanged.
do $migration$
begin
  if to_regclass('public.conversation_members') is null then
    execute $view$
      create view public.conversation_members
      with (security_invoker = true)
      as
      select conversation_id, user_id
      from public.conversation_participants
    $view$;
    execute 'revoke all on public.conversation_members from public, anon, authenticated';
  end if;
end;
$migration$;
