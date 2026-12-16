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

-- Production calls the applicant column applicant_id; the generic
-- applications table calls it teen_id. Extend only the generic compatibility
-- view, and only when the production-facing alias is missing.
do $migration$
begin
  if exists (
    select 1 from pg_catalog.pg_class relation
    join pg_catalog.pg_namespace namespace on namespace.oid = relation.relnamespace
    where namespace.nspname = 'public'
      and relation.relname = 'job_applications'
      and relation.relkind = 'v'
  ) and not exists (
    select 1
    from pg_catalog.pg_attribute
    where attrelid = 'public.job_applications'::regclass
      and attname = 'applicant_id'
      and not attisdropped
  ) then
    execute $view$
      create or replace view public.job_applications
      with (security_invoker = true)
      as
      select application.*, application.teen_id as applicant_id
      from public.applications application
    $view$;
  end if;
end;
$migration$;

-- The production message table also carries its conversation ID directly.
-- Generic messages carry a thread ID, which maps to conversations through
-- conversations.legacy_thread_id. Derive this field server-side so clients
-- cannot attach a message to a different conversation.
do $migration$
begin
  if not exists (
    select 1
    from pg_catalog.pg_attribute
    where attrelid = 'public.messages'::regclass
      and attname = 'conversation_id'
      and not attisdropped
  ) then
    alter table public.messages
      add column conversation_id uuid
      references public.conversations(id) on delete cascade;

    execute $function$
      create or replace function private.sync_generic_message_conversation_id()
      returns trigger
      language plpgsql
      security definer
      set search_path = ''
      as $body$
      begin
        select conversation.id into new.conversation_id
        from public.conversations conversation
        where conversation.legacy_thread_id = new.thread_id;
        if new.conversation_id is null then
          raise exception 'message_conversation_required';
        end if;
        return new;
      end;
      $body$
    $function$;
    revoke all on function private.sync_generic_message_conversation_id() from public, anon, authenticated;
    drop trigger if exists messages_sync_generic_conversation_id on public.messages;
    create trigger messages_sync_generic_conversation_id
      before insert or update of thread_id, conversation_id
      on public.messages
      for each row
      execute function private.sync_generic_message_conversation_id();
  end if;
end;
$migration$;
