begin;

create table public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete restrict,
  subject text not null check (char_length(btrim(subject)) between 5 and 120),
  category text not null check (category in ('account', 'verification', 'safety', 'gig', 'payment', 'privacy', 'other')),
  description text not null check (char_length(btrim(description)) between 10 and 4000),
  status text not null default 'open' check (status in ('open', 'in_progress', 'waiting_on_user', 'resolved', 'closed')),
  priority text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  assigned_to uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_message_at timestamptz not null default now(),
  closed_at timestamptz
);

create table public.support_ticket_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete restrict,
  body text not null check (char_length(btrim(body)) between 1 and 4000),
  is_internal boolean not null default false,
  created_at timestamptz not null default now()
);

create index support_tickets_requester_created_idx
  on public.support_tickets (requester_id, created_at desc);
create index support_tickets_queue_idx
  on public.support_tickets (status, priority, last_message_at desc);
create index support_ticket_messages_ticket_created_idx
  on public.support_ticket_messages (ticket_id, created_at asc);

alter table public.support_tickets enable row level security;
alter table public.support_ticket_messages enable row level security;

revoke all on table public.support_tickets from anon, authenticated;
revoke all on table public.support_ticket_messages from anon, authenticated;
grant select on table public.support_tickets to authenticated;
grant select on table public.support_ticket_messages to authenticated;

create policy support_tickets_select_owner_or_staff
on public.support_tickets
for select
to authenticated
using (
  requester_id = (select auth.uid())
  or private.has_staff_role(array['admin', 'moderator']::public.mort_role[])
);

create policy support_ticket_messages_select_owner_or_staff
on public.support_ticket_messages
for select
to authenticated
using (
  exists (
    select 1
    from public.support_tickets t
    where t.id = support_ticket_messages.ticket_id
      and (
        (t.requester_id = (select auth.uid()) and not support_ticket_messages.is_internal)
        or private.has_staff_role(array['admin', 'moderator']::public.mort_role[])
      )
  )
);

comment on table public.support_tickets is
  'Private support cases. Requesters and active staff can read; writes occur only through guarded RPCs.';
comment on table public.support_ticket_messages is
  'Private support conversation. Internal staff notes are never visible to requesters. Attachments are intentionally unsupported.';

create or replace function private.create_my_support_ticket_internal(
  p_subject text,
  p_category text,
  p_description text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_subject text := btrim(coalesce(p_subject, ''));
  v_description text := btrim(coalesce(p_description, ''));
  v_recent_count integer;
  v_ticket_id uuid;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;

  if not exists (
    select 1
    from public.profiles p
    where p.id = v_user
      and p.account_status in ('active', 'pending')
  ) then
    return jsonb_build_object('ok', false, 'code', 'account_unavailable');
  end if;

  if char_length(v_subject) < 5 or char_length(v_subject) > 120 then
    return jsonb_build_object('ok', false, 'code', 'subject_invalid');
  end if;

  if p_category is null
    or p_category not in ('account', 'verification', 'safety', 'gig', 'payment', 'privacy', 'other')
  then
    return jsonb_build_object('ok', false, 'code', 'category_invalid');
  end if;

  if char_length(v_description) < 10 or char_length(v_description) > 4000 then
    return jsonb_build_object('ok', false, 'code', 'description_invalid');
  end if;

  -- Serialize per-account ticket creation so concurrent requests cannot
  -- bypass the five-ticket rolling 24-hour limit.
  perform pg_advisory_xact_lock(hashtextextended(v_user::text, 0));

  select count(*)::integer
    into v_recent_count
    from public.support_tickets t
   where t.requester_id = v_user
     and t.created_at > now() - interval '24 hours';

  if v_recent_count >= 5 then
    return jsonb_build_object('ok', false, 'code', 'ticket_rate_limited');
  end if;

  insert into public.support_tickets (requester_id, subject, category, description)
  values (v_user, v_subject, p_category, v_description)
  returning id into v_ticket_id;

  return jsonb_build_object('ok', true, 'ticket_id', v_ticket_id);
end;
$function$;

create or replace function private.reply_my_support_ticket_internal(
  p_ticket_id uuid,
  p_body text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_body text := btrim(coalesce(p_body, ''));
  v_ticket public.support_tickets%rowtype;
  v_message_id uuid;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;

  if char_length(v_body) < 1 or char_length(v_body) > 4000 then
    return jsonb_build_object('ok', false, 'code', 'message_invalid');
  end if;

  select *
    into v_ticket
    from public.support_tickets t
   where t.id = p_ticket_id
     and t.requester_id = v_user
   for update;

  if not found then
    return jsonb_build_object('ok', false, 'code', 'ticket_not_found');
  end if;

  if v_ticket.status in ('resolved', 'closed') then
    return jsonb_build_object('ok', false, 'code', 'ticket_closed');
  end if;

  insert into public.support_ticket_messages (ticket_id, sender_id, body, is_internal)
  values (v_ticket.id, v_user, v_body, false)
  returning id into v_message_id;

  update public.support_tickets
     set status = case when status = 'waiting_on_user' then 'open' else status end,
         updated_at = now(),
         last_message_at = now()
   where id = v_ticket.id;

  return jsonb_build_object('ok', true, 'ticket_id', v_ticket.id, 'message_id', v_message_id);
end;
$function$;

create or replace function private.admin_update_support_ticket_internal(
  p_ticket_id uuid,
  p_status text,
  p_priority text,
  p_reason text,
  p_message text default null,
  p_is_internal boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_reason text := btrim(coalesce(p_reason, ''));
  v_message text := nullif(btrim(coalesce(p_message, '')), '');
  v_before public.support_tickets%rowtype;
  v_after public.support_tickets%rowtype;
  v_message_id uuid;
begin
  if v_actor is null
    or not private.has_staff_role(array['admin', 'moderator']::public.mort_role[])
  then
    return jsonb_build_object('ok', false, 'code', 'staff_required');
  end if;

  if p_ticket_id is null then
    return jsonb_build_object('ok', false, 'code', 'ticket_id_required');
  end if;

  if p_status is null
    or p_status not in ('open', 'in_progress', 'waiting_on_user', 'resolved', 'closed')
  then
    return jsonb_build_object('ok', false, 'code', 'status_invalid');
  end if;

  if p_priority is null or p_priority not in ('low', 'normal', 'high', 'urgent') then
    return jsonb_build_object('ok', false, 'code', 'priority_invalid');
  end if;

  if char_length(v_reason) < 10 or char_length(v_reason) > 1000 then
    return jsonb_build_object('ok', false, 'code', 'audit_reason_invalid');
  end if;

  if v_message is not null and char_length(v_message) > 4000 then
    return jsonb_build_object('ok', false, 'code', 'message_invalid');
  end if;

  select *
    into v_before
    from public.support_tickets t
   where t.id = p_ticket_id
   for update;

  if not found then
    return jsonb_build_object('ok', false, 'code', 'ticket_not_found');
  end if;

  update public.support_tickets
     set status = p_status,
         priority = p_priority,
         updated_at = now(),
         last_message_at = case when v_message is not null then now() else last_message_at end,
         closed_at = case
           when p_status in ('resolved', 'closed') then coalesce(closed_at, now())
           else null
         end
   where id = p_ticket_id
   returning * into v_after;

  if v_message is not null then
    insert into public.support_ticket_messages (
      ticket_id, sender_id, body, is_internal
    )
    values (
      p_ticket_id, v_actor, v_message, coalesce(p_is_internal, false)
    )
    returning id into v_message_id;
  end if;

  if v_before.status is distinct from v_after.status
    or v_before.priority is distinct from v_after.priority
    or v_message is not null
  then
    insert into public.admin_audit_log (
      actor_id, action, target_type, target_id, reason, metadata
    )
    values (
      v_actor,
      'support_ticket_review_updated',
      'support_ticket',
      p_ticket_id::text,
      v_reason,
      jsonb_build_object(
        'before', jsonb_build_object('status', v_before.status, 'priority', v_before.priority),
        'after', jsonb_build_object('status', v_after.status, 'priority', v_after.priority),
        'message_visibility', case
          when v_message is null then 'none'
          when coalesce(p_is_internal, false) then 'staff_only'
          else 'requester_visible'
        end
      )
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'ticket_id', p_ticket_id,
    'status', v_after.status,
    'priority', v_after.priority,
    'message_id', v_message_id
  );
end;
$function$;

revoke all on function private.create_my_support_ticket_internal(text, text, text)
  from public, anon, authenticated;
revoke all on function private.reply_my_support_ticket_internal(uuid, text)
  from public, anon, authenticated;
revoke all on function private.admin_update_support_ticket_internal(uuid, text, text, text, text, boolean)
  from public, anon, authenticated;

grant execute on function private.create_my_support_ticket_internal(text, text, text) to authenticated;
grant execute on function private.reply_my_support_ticket_internal(uuid, text) to authenticated;
grant execute on function private.admin_update_support_ticket_internal(uuid, text, text, text, text, boolean) to authenticated;

create or replace function public.create_my_support_ticket_v1(
  p_subject text,
  p_category text,
  p_description text
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.create_my_support_ticket_internal(p_subject, p_category, p_description);
$function$;

create or replace function public.reply_my_support_ticket_v1(
  p_ticket_id uuid,
  p_body text
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.reply_my_support_ticket_internal(p_ticket_id, p_body);
$function$;

create or replace function public.admin_update_support_ticket_v1(
  p_ticket_id uuid,
  p_status text,
  p_priority text,
  p_reason text,
  p_message text default null,
  p_is_internal boolean default false
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.admin_update_support_ticket_internal(
    p_ticket_id, p_status, p_priority, p_reason, p_message, p_is_internal
  );
$function$;

revoke all on function public.create_my_support_ticket_v1(text, text, text) from public, anon;
revoke all on function public.reply_my_support_ticket_v1(uuid, text) from public, anon;
revoke all on function public.admin_update_support_ticket_v1(uuid, text, text, text, text, boolean) from public, anon;

grant execute on function public.create_my_support_ticket_v1(text, text, text) to authenticated;
grant execute on function public.reply_my_support_ticket_v1(uuid, text) to authenticated;
grant execute on function public.admin_update_support_ticket_v1(uuid, text, text, text, text, boolean) to authenticated;

commit;
