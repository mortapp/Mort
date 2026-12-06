-- The production schema has a physical user_blocks table. The generic
-- app schema stores the same participant relation in public.blocks. Expose
-- a read-only security-invoker compatibility view only when user_blocks is
-- absent; never replace or alter the production physical table.

begin;

do $compat$
declare
  v_kind "char";
begin
  select c.relkind
    into v_kind
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relname = 'user_blocks';

  if v_kind is null then
    execute $view$
      create view public.user_blocks
      with (security_invoker = true)
      as
      select
        blocker_id,
        blocked_id,
        null::text as reason,
        created_at
      from public.blocks
    $view$;
    v_kind := 'v';
  elsif v_kind = 'v' then
    execute $view$
      create or replace view public.user_blocks
      with (security_invoker = true)
      as
      select
        blocker_id,
        blocked_id,
        null::text as reason,
        created_at
      from public.blocks
    $view$;
  elsif v_kind not in ('r', 'p') then
    raise exception 'user_blocks_relation_kind_unsupported';
  end if;

  if v_kind = 'v' then
    execute 'revoke all on table public.user_blocks from public, anon, authenticated, service_role';
    execute 'grant select on table public.user_blocks to authenticated, service_role';
    execute 'comment on view public.user_blocks is ''Generic-schema read-only compatibility view over blocks. Uses security_invoker so underlying participant RLS is preserved; production physical table is left untouched.''';
  end if;
end;
$compat$;

commit;
