-- Production port of the canonical MORT human-support model.
--
-- Source of truth (generic chain): 202607070001_initial_mort (base tables),
-- 20260722202139_mort_0_9_3_support_execution_evidence_payments (ticket core,
-- evidence), 20260722214515 (draft evidence removal), 20260722222534 (signed
-- URL rate limit), 20260730063000 (evidence idempotency), 20260730080000
-- (human operations: queue, claim, assignment, notes, appeals, aging).
--
-- Production schema differences handled here (verified 2026-12-12):
--   * no payment_disputes; disputes are public.disputes(assignment_id) bound to
--     public.job_assignments(teen_user_id, adult_user_id).
--   * no public.applications; applications are public.job_applications(applicant_id).
--   * no admin_safety_role/has_admin_safety_role, is_profile_active,
--     check_rate_limit/record_rate_limit_event, support_action_audit,
--     support_attachments (chatbot). Staff authority comes from the
--     authoritative private.user_roles table plus explicit, expiring
--     private.support_staff_assignments — never profiles.role.
--
-- Hardening beyond the canonical model:
--   * staff cannot handle their own ticket (conflict of interest);
--   * related job/application/contract/dispute must be the caller's AND
--     mutually consistent (no combining unrelated records);
--   * ticket creation is idempotent under concurrency (unique request key,
--     advisory lock) and payload-bound (replays with different content fail);
--   * rate limits are atomic (check-and-record in one locked step).
--
-- Additive only: no existing production table, function or policy is changed.
-- Edge Functions stay fail-closed until SUPPORT_SCHEMA_READY is set separately.

-- ---------------------------------------------------------------------------
-- Staff role helpers
-- ---------------------------------------------------------------------------
create table private.support_staff_assignments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role_key text not null,
  assigned_by uuid not null references auth.users(id) on delete restrict,
  reason text not null,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  constraint support_staff_role_key_check check (role_key in ('support_agent', 'support_manager', 'safety_reviewer')),
  constraint support_staff_reason_check check (char_length(btrim(reason)) between 8 and 500),
  constraint support_staff_expiry_check check (expires_at > created_at),
  constraint support_staff_not_self_assigned check (assigned_by <> user_id)
);
alter table private.support_staff_assignments enable row level security;
alter table private.support_staff_assignments force row level security;
revoke all on private.support_staff_assignments from public, anon, authenticated;
grant all on private.support_staff_assignments to service_role;
create index support_staff_active_idx
  on private.support_staff_assignments(user_id, role_key, expires_at) where revoked_at is null;

create or replace function private.has_support_role(p_user_id uuid, p_roles text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null
    and exists (
      select 1 from public.profiles profile
      where profile.id = p_user_id
        and profile.account_status = 'active'
        and (profile.blocked_until is null or profile.blocked_until < now())
    )
    and (
      exists (
        select 1 from private.support_staff_assignments assignment
        where assignment.user_id = p_user_id
          and assignment.role_key = any(p_roles)
          and assignment.revoked_at is null
          and assignment.expires_at > now()
      )
      -- Administrators hold every support role.
      or exists (
        select 1 from private.user_roles role_row
        where role_row.user_id = p_user_id and role_row.role = 'admin'::public.mort_role
      )
      -- Moderators act as support agents and safety reviewers, not managers.
      or (
        p_roles && array['support_agent', 'safety_reviewer']
        and exists (
          select 1 from private.user_roles role_row
          where role_row.user_id = p_user_id and role_row.role = 'moderator'::public.mort_role
        )
      )
    )
$$;
revoke all on function private.has_support_role(uuid, text[]) from public, anon, authenticated;
grant execute on function private.has_support_role(uuid, text[]) to service_role;

-- ---------------------------------------------------------------------------
-- Rate limiting and audit
-- ---------------------------------------------------------------------------
create table private.support_rate_limit_events (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  action text not null,
  created_at timestamptz not null default now()
);
create index support_rate_limit_lookup_idx
  on private.support_rate_limit_events(user_id, action, created_at desc);
alter table private.support_rate_limit_events enable row level security;
alter table private.support_rate_limit_events force row level security;
revoke all on private.support_rate_limit_events from public, anon, authenticated;
grant all on private.support_rate_limit_events to service_role;

-- Atomic check-and-record. Returns false when the caller is over the limit.
create or replace function private.support_take_rate_limit(
  p_user_id uuid, p_action text, p_limit integer, p_window_seconds integer
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if p_user_id is null or p_action !~ '^[a-z0-9_]{2,80}$' or p_limit < 1 or p_window_seconds < 1 then
    return false;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('support_rl:' || p_user_id::text || ':' || p_action, 0)
  );
  select count(*) into v_count from private.support_rate_limit_events
  where user_id = p_user_id and action = p_action
    and created_at >= now() - make_interval(secs => p_window_seconds);
  if v_count >= p_limit then
    return false;
  end if;
  insert into private.support_rate_limit_events(user_id, action) values (p_user_id, p_action);
  return true;
end;
$$;
revoke all on function private.support_take_rate_limit(uuid, text, integer, integer) from public, anon, authenticated;
grant execute on function private.support_take_rate_limit(uuid, text, integer, integer) to service_role;

create table public.support_action_audit (
  id bigint generated always as identity primary key,
  actor_id uuid references public.profiles(id) on delete set null,
  ticket_id uuid,
  action text not null check (char_length(action) between 3 and 80),
  authorization_basis text not null check (char_length(authorization_basis) between 3 and 80),
  target_type text,
  target_id uuid,
  correlation_id uuid not null default gen_random_uuid(),
  safe_metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(safe_metadata) = 'object'),
  created_at timestamptz not null default now()
);
create index support_action_audit_actor_idx on public.support_action_audit(actor_id, created_at desc);
create index support_action_audit_ticket_idx on public.support_action_audit(ticket_id, created_at desc);
alter table public.support_action_audit enable row level security;
alter table public.support_action_audit force row level security;
revoke all on public.support_action_audit from public, anon, authenticated;
grant all on public.support_action_audit to service_role;

-- ---------------------------------------------------------------------------
-- Operation policy (staffing is an external gate until set by an operator)
-- ---------------------------------------------------------------------------
create table public.support_operation_policies (
  singleton boolean primary key default true,
  staffing_status text not null default 'external_gate_unstaffed',
  timezone text not null default 'America/Indiana/Indianapolis',
  support_hours jsonb not null default '{"display":"Not staffed yet","days":[]}'::jsonb,
  normal_first_response_target_minutes integer not null default 1440,
  high_first_response_target_minutes integer not null default 240,
  urgent_escalation_target_minutes integer not null default 15,
  targets_are_commitments boolean not null default false,
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint support_operation_policy_singleton check (singleton),
  constraint support_operation_staffing_check check (
    staffing_status in ('external_gate_unstaffed', 'closed_pilot_staffed', 'production_staffed')),
  constraint support_operation_hours_check check (jsonb_typeof(support_hours) = 'object'),
  constraint support_operation_normal_target_check check (normal_first_response_target_minutes between 30 and 10080),
  constraint support_operation_high_target_check check (high_first_response_target_minutes between 15 and 2880),
  constraint support_operation_urgent_target_check check (urgent_escalation_target_minutes between 5 and 240),
  constraint support_operation_commitment_check check (not targets_are_commitments or staffing_status = 'production_staffed')
);
alter table public.support_operation_policies enable row level security;
alter table public.support_operation_policies force row level security;
revoke all on public.support_operation_policies from public, anon, authenticated;
grant all on public.support_operation_policies to service_role;
insert into public.support_operation_policies(singleton) values (true) on conflict (singleton) do nothing;

-- ---------------------------------------------------------------------------
-- Tickets and messages (canonical final shape)
-- ---------------------------------------------------------------------------
create table public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references public.profiles(id) on delete cascade,
  subject text not null,
  status text not null default 'open',
  case_number text not null default ('MORT-' || upper(substr(encode(extensions.gen_random_bytes(8), 'hex'), 1, 12))),
  category text not null default 'other',
  priority text not null default 'normal',
  source text not null default 'human_support',
  related_job_id uuid references public.jobs(id) on delete set null,
  related_application_id uuid references public.job_applications(id) on delete set null,
  related_contract_id uuid references public.job_contracts(id) on delete set null,
  related_dispute_id uuid references public.disputes(id) on delete set null,
  assigned_support_user_id uuid references public.profiles(id) on delete set null,
  last_user_message_at timestamptz,
  last_staff_message_at timestamptz,
  waiting_on_party text not null default 'staff',
  resolution_code text,
  closed_reason text,
  ai_assisted boolean not null default false,
  human_reviewed boolean not null default false,
  safe_attachment_count integer not null default 0,
  human_review_requested_at timestamptz,
  reopened_at timestamptz,
  closed_at timestamptz,
  queue_key text not null default 'support',
  case_kind text not null default 'standard',
  appeal_of_ticket_id uuid references public.support_tickets(id) on delete restrict,
  assigned_at timestamptz,
  first_response_due_at timestamptz,
  urgent_escalation_due_at timestamptz,
  first_human_response_at timestamptz,
  escalation_summary jsonb not null default '{}'::jsonb,
  last_aging_evaluated_at timestamptz,
  client_request_id uuid,
  request_sha256 text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint support_tickets_subject_check check (char_length(btrim(subject)) between 4 and 120),
  constraint support_tickets_status check (status in ('open', 'waiting', 'waiting_on_user', 'waiting_on_staff', 'under_review', 'resolved', 'closed')),
  constraint support_tickets_category_check check (category in (
    'account_sign_in', 'profile_avatar', 'verification', 'job_application', 'start_finish_pin',
    'job_cancellation', 'payment_compensation', 'adult_refused_completion', 'teen_abandonment',
    'evidence_submission', 'report_block', 'privacy_deletion', 'mort_plus_play_billing', 'other')),
  constraint support_tickets_priority_check check (priority in ('low', 'normal', 'high', 'urgent_safety')),
  constraint support_tickets_source_check check (source in ('faq', 'automated_support', 'human_support', 'email_fallback', 'payment_dispute')),
  constraint support_tickets_waiting_check check (waiting_on_party in ('user', 'staff', 'none')),
  constraint support_tickets_attachment_count_check check (safe_attachment_count between 0 and 8),
  constraint support_ticket_queue_key_check check (queue_key in ('support', 'trust_safety', 'privacy', 'billing')),
  constraint support_ticket_case_kind_check check (case_kind in ('standard', 'appeal')),
  constraint support_ticket_appeal_shape_check check (
    (case_kind = 'standard' and appeal_of_ticket_id is null)
    or (case_kind = 'appeal' and appeal_of_ticket_id is not null)),
  constraint support_ticket_escalation_summary_check check (jsonb_typeof(escalation_summary) = 'object'),
  constraint support_ticket_request_hash_check check (request_sha256 is null or request_sha256 ~ '^[a-f0-9]{64}$')
);
create unique index support_tickets_case_number_idx on public.support_tickets(case_number);
create unique index support_tickets_request_idx on public.support_tickets(requester_id, client_request_id)
  where client_request_id is not null;
create index support_tickets_requester_created_idx on public.support_tickets(requester_id, created_at desc);
create index support_tickets_queue_v2_idx on public.support_tickets(status, priority, last_user_message_at desc nulls last, created_at);
create unique index support_ticket_one_appeal_idx on public.support_tickets(requester_id, appeal_of_ticket_id) where case_kind = 'appeal';
create index support_ticket_response_due_idx on public.support_tickets(first_response_due_at)
  where first_human_response_at is null and status not in ('resolved', 'closed');
create index support_ticket_assignment_queue_idx on public.support_tickets(queue_key, assigned_support_user_id, priority, first_response_due_at);
create index support_tickets_related_job_idx on public.support_tickets(related_job_id) where related_job_id is not null;
create index support_tickets_related_application_idx on public.support_tickets(related_application_id) where related_application_id is not null;
create index support_tickets_related_contract_idx on public.support_tickets(related_contract_id) where related_contract_id is not null;
create index support_tickets_related_dispute_idx on public.support_tickets(related_dispute_id) where related_dispute_id is not null;
create index support_tickets_assignee_idx on public.support_tickets(assigned_support_user_id) where assigned_support_user_id is not null;
create index support_tickets_appeal_of_idx on public.support_tickets(appeal_of_ticket_id) where appeal_of_ticket_id is not null;

create table public.support_ticket_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  sender_id uuid references public.profiles(id) on delete set null,
  body text not null,
  sender_kind text not null default 'user',
  message_source text not null default 'human_support',
  staff_visible_only boolean not null default false,
  client_request_id uuid,
  safe_attachment_count integer not null default 0,
  edited_at timestamptz,
  created_at timestamptz not null default now(),
  constraint support_ticket_message_body_check check (char_length(btrim(body)) between 1 and 4000),
  constraint support_ticket_message_sender_kind_check check (sender_kind in ('user', 'automated_support', 'support_staff', 'system')),
  constraint support_ticket_message_source_check check (message_source in ('faq', 'automated_support', 'human_support', 'email_fallback', 'payment_dispute')),
  constraint support_ticket_message_sender_check check (sender_kind in ('automated_support', 'system', 'support_staff') or sender_id is not null),
  -- support_staff rows may lose sender_id when a staff profile is deleted
  -- (ON DELETE SET NULL); user rows cascade away with their ticket.
  constraint support_ticket_message_attachment_count_check check (safe_attachment_count between 0 and 8)
);
create unique index support_ticket_message_request_idx
  on public.support_ticket_messages(ticket_id, sender_id, client_request_id) where client_request_id is not null;
create index support_ticket_messages_ticket_created_idx on public.support_ticket_messages(ticket_id, created_at);
create index support_ticket_messages_sender_idx on public.support_ticket_messages(sender_id) where sender_id is not null;

create table public.support_ticket_audit_events (
  id bigint generated always as identity primary key,
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  actor_id uuid references public.profiles(id) on delete set null,
  event_type text not null check (char_length(event_type) between 3 and 80),
  from_status text,
  to_status text,
  safe_metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(safe_metadata) = 'object'),
  created_at timestamptz not null default now()
);
create index support_ticket_audit_ticket_idx on public.support_ticket_audit_events(ticket_id, created_at);
create index support_ticket_audit_actor_idx on public.support_ticket_audit_events(actor_id) where actor_id is not null;

create table public.support_internal_notes (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  author_id uuid not null references public.profiles(id) on delete restrict,
  note_kind text not null default 'case_note',
  body text not null,
  body_sha256 text not null,
  client_request_id uuid not null,
  created_at timestamptz not null default now(),
  constraint support_internal_note_kind_check check (note_kind in ('case_note', 'handoff_summary', 'safety_review', 'appeal_review')),
  constraint support_internal_note_body_check check (char_length(btrim(body)) between 3 and 2000),
  constraint support_internal_note_hash_check check (body_sha256 ~ '^[a-f0-9]{64}$'),
  unique (ticket_id, author_id, client_request_id)
);
create index support_internal_notes_ticket_idx on public.support_internal_notes(ticket_id, created_at);
create index support_internal_notes_author_idx on public.support_internal_notes(author_id);

create table public.support_ticket_appeals (
  id uuid primary key default gen_random_uuid(),
  original_ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  appeal_ticket_id uuid not null unique references public.support_tickets(id) on delete cascade,
  requester_id uuid not null references public.profiles(id) on delete cascade,
  client_request_id uuid not null,
  reason_sha256 text not null,
  created_at timestamptz not null default now(),
  constraint support_ticket_appeal_hash_check check (reason_sha256 ~ '^[a-f0-9]{64}$'),
  unique (requester_id, client_request_id),
  unique (requester_id, original_ticket_id)
);
create index support_ticket_appeals_original_idx on public.support_ticket_appeals(original_ticket_id);

create table public.support_backlog_alerts (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  alert_type text not null,
  severity text not null,
  target_at timestamptz not null,
  detected_at timestamptz not null default now(),
  resolved_at timestamptz,
  safe_metadata jsonb not null default '{}'::jsonb,
  constraint support_backlog_alert_type_check check (alert_type in ('first_response_overdue', 'urgent_escalation_overdue', 'waiting_staff_24h')),
  constraint support_backlog_alert_severity_check check (severity in ('warning', 'high', 'urgent')),
  constraint support_backlog_alert_metadata_check check (jsonb_typeof(safe_metadata) = 'object')
);
create unique index support_backlog_alert_active_idx on public.support_backlog_alerts(ticket_id, alert_type) where resolved_at is null;
create index support_backlog_alert_queue_idx on public.support_backlog_alerts(severity, detected_at) where resolved_at is null;

-- Evidence. owner/ticket/dispute links RESTRICT: submitted or preserved
-- evidence intentionally blocks hard deletion of its owner or subject.
create table public.support_evidence_attachments (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete restrict,
  ticket_id uuid references public.support_tickets(id) on delete restrict,
  dispute_id uuid references public.disputes(id) on delete restrict,
  bucket_id text not null default 'support-evidence',
  object_path text not null unique,
  evidence_category text not null,
  statement text,
  content_type text not null default 'image/jpeg',
  processed_byte_size integer not null,
  sha256 text not null,
  status text not null default 'draft',
  review_status text not null default 'not_reviewed',
  retention_delete_at timestamptz not null default (now() + interval '180 days'),
  preservation_hold boolean not null default false,
  submitted_at timestamptz,
  registration_request_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint support_evidence_subject_check check (ticket_id is not null or dispute_id is not null),
  constraint support_evidence_bucket_check check (bucket_id = 'support-evidence'),
  constraint support_evidence_path_check check (object_path ~ ('^' || owner_id::text || '/[0-9a-f-]{36}[.]jpg$')),
  constraint support_evidence_category_check check (evidence_category in ('before_photo', 'after_photo', 'work_result', 'mort_message_screenshot', 'time_note_attachment')),
  constraint support_evidence_content_check check (content_type = 'image/jpeg' and processed_byte_size between 1 and 4194304),
  constraint support_evidence_hash_check check (sha256 ~ '^[a-f0-9]{64}$'),
  constraint support_evidence_status_check check (status in ('draft', 'submitted', 'under_review', 'preserved', 'deleted')),
  constraint support_evidence_review_check check (review_status in ('not_reviewed', 'queued', 'viewed', 'accepted_for_review', 'rejected_type'))
);
create index support_evidence_ticket_idx on public.support_evidence_attachments(ticket_id, created_at);
create index support_evidence_dispute_idx on public.support_evidence_attachments(dispute_id, created_at);
create index support_evidence_owner_idx on public.support_evidence_attachments(owner_id);
create index support_evidence_retention_idx on public.support_evidence_attachments(retention_delete_at) where preservation_hold = false;
create unique index support_evidence_owner_registration_request_idx
  on public.support_evidence_attachments(owner_id, registration_request_id) where registration_request_id is not null;

create table public.support_evidence_access_events (
  id bigint generated always as identity primary key,
  evidence_id uuid not null references public.support_evidence_attachments(id) on delete restrict,
  actor_id uuid references public.profiles(id) on delete set null,
  access_type text not null,
  authorization_basis text not null,
  created_at timestamptz not null default now(),
  constraint support_evidence_access_type_check check (access_type in ('signed_url_created', 'review_opened', 'metadata_read', 'preservation_hold_set', 'preservation_hold_released'))
);
create index support_evidence_access_evidence_idx on public.support_evidence_access_events(evidence_id, created_at);
create index support_evidence_access_actor_idx on public.support_evidence_access_events(actor_id) where actor_id is not null;

-- Audit trails are append-only for every role except the table owner.
create or replace function private.support_audit_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'support_audit_append_only' using errcode = '42501';
end;
$$;
revoke all on function private.support_audit_append_only() from public, anon, authenticated;
create trigger support_ticket_audit_append_only before update on public.support_ticket_audit_events
  for each row execute function private.support_audit_append_only();
create trigger support_evidence_access_append_only before update or delete on public.support_evidence_access_events
  for each row execute function private.support_audit_append_only();
create trigger support_action_audit_append_only before update or delete on public.support_action_audit
  for each row execute function private.support_audit_append_only();

-- Response targets and updated_at.
create or replace function private.support_apply_response_targets()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  policy public.support_operation_policies%rowtype;
  target_minutes integer;
begin
  select * into policy from public.support_operation_policies where singleton = true;
  target_minutes := case
    when new.priority = 'urgent_safety' then policy.urgent_escalation_target_minutes
    when new.priority = 'high' then policy.high_first_response_target_minutes
    else policy.normal_first_response_target_minutes
  end;
  if tg_op = 'INSERT' or new.priority is distinct from old.priority or new.first_response_due_at is null then
    new.first_response_due_at := coalesce(new.created_at, now()) + make_interval(mins => target_minutes);
    new.urgent_escalation_due_at := case
      when new.priority = 'urgent_safety'
        then coalesce(new.created_at, now()) + make_interval(mins => policy.urgent_escalation_target_minutes)
      else null
    end;
  end if;
  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;
  return new;
end;
$$;
revoke all on function private.support_apply_response_targets() from public, anon, authenticated;
create trigger support_ticket_response_targets
  before insert or update on public.support_tickets
  for each row execute function private.support_apply_response_targets();

-- ---------------------------------------------------------------------------
-- Access helpers
-- ---------------------------------------------------------------------------
-- Staff handling scope. A staff member never handles their own ticket.
create or replace function private.can_staff_handle_support_ticket(p_ticket_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.support_tickets ticket
    where ticket.id = p_ticket_id
      and ticket.requester_id <> p_user_id
      and (
        private.has_support_role(p_user_id, array['support_manager'])
        or (
          private.has_support_role(p_user_id, array['support_agent'])
          and ticket.priority <> 'urgent_safety'
          and (ticket.assigned_support_user_id is null or ticket.assigned_support_user_id = p_user_id)
        )
        or (
          private.has_support_role(p_user_id, array['safety_reviewer'])
          and ticket.priority in ('high', 'urgent_safety')
          and (ticket.assigned_support_user_id is null or ticket.assigned_support_user_id = p_user_id)
        )
      )
  )
$$;
revoke all on function private.can_staff_handle_support_ticket(uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_staff_handle_support_ticket(uuid, uuid) to service_role;

create or replace function private.can_access_support_ticket(p_ticket_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null and (
    exists (select 1 from public.support_tickets t where t.id = p_ticket_id and t.requester_id = p_user_id)
    or private.can_staff_handle_support_ticket(p_ticket_id, p_user_id)
  )
$$;
revoke all on function private.can_access_support_ticket(uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_access_support_ticket(uuid, uuid) to service_role;

-- Every related record must belong to the caller and all supplied records
-- must describe the same job / application / contract / dispute chain.
create or replace function private.can_link_support_subject(
  p_user_id uuid, p_job_id uuid, p_application_id uuid, p_contract_id uuid, p_dispute_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_job uuid := p_job_id;
  v_application uuid := p_application_id;
  v_found uuid;
  v_dispute_job uuid;
  v_dispute_application uuid;
begin
  if p_user_id is null then return false; end if;

  if p_job_id is not null and not exists (
    select 1 from public.jobs job
    where job.id = p_job_id and (
      job.poster_id = p_user_id
      or exists (select 1 from public.job_applications a where a.job_id = job.id and a.applicant_id = p_user_id)
      or exists (select 1 from public.job_assignments s where s.job_id = job.id and p_user_id in (s.teen_user_id, s.adult_user_id))
    )
  ) then return false; end if;

  if p_application_id is not null then
    select a.job_id into v_found
    from public.job_applications a join public.jobs job on job.id = a.job_id
    where a.id = p_application_id and p_user_id in (a.applicant_id, job.poster_id);
    if v_found is null or (v_job is not null and v_found <> v_job) then return false; end if;
    v_job := v_found;
  end if;

  if p_contract_id is not null then
    v_found := null;
    select c.job_id into v_found from public.job_contracts c
    where c.id = p_contract_id and p_user_id in (c.teen_id, c.adult_id)
      and (v_application is null or c.application_id = v_application);
    if v_found is null or (v_job is not null and v_found <> v_job) then return false; end if;
    v_job := v_found;
    if v_application is null then
      select c.application_id into v_application from public.job_contracts c where c.id = p_contract_id;
    end if;
  end if;

  if p_dispute_id is not null then
    select s.job_id, s.application_id into v_dispute_job, v_dispute_application
    from public.disputes d join public.job_assignments s on s.id = d.assignment_id
    where d.id = p_dispute_id and p_user_id in (s.teen_user_id, s.adult_user_id);
    if v_dispute_job is null then return false; end if;
    if v_job is not null and v_dispute_job <> v_job then return false; end if;
    if v_application is not null and v_dispute_application is distinct from v_application then return false; end if;
  end if;

  return true;
end;
$$;
revoke all on function private.can_link_support_subject(uuid, uuid, uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_link_support_subject(uuid, uuid, uuid, uuid, uuid) to service_role;

create or replace function private.can_access_support_evidence(p_evidence_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.support_evidence_attachments evidence
    where evidence.id = p_evidence_id and evidence.status <> 'deleted' and (
      evidence.owner_id = p_user_id
      or (evidence.ticket_id is not null and private.can_staff_handle_support_ticket(evidence.ticket_id, p_user_id))
      or (
        evidence.owner_id <> p_user_id
        and private.has_support_role(p_user_id, array['support_manager', 'safety_reviewer'])
        and not exists (
          select 1 from public.support_tickets t
          where t.id = evidence.ticket_id and t.requester_id = p_user_id
        )
      )
    )
  )
$$;
revoke all on function private.can_access_support_evidence(uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_access_support_evidence(uuid, uuid) to service_role;

create or replace function private.support_caller_is_active(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null and exists (
    select 1 from public.profiles profile
    where profile.id = p_user_id and profile.account_status = 'active'
      and (profile.blocked_until is null or profile.blocked_until < now())
  )
$$;
revoke all on function private.support_caller_is_active(uuid) from public, anon, authenticated;
grant execute on function private.support_caller_is_active(uuid) to service_role;

-- Caller-bound policy helpers. RLS policies run as the querying role, so they
-- need EXECUTE; these wrappers bind to auth.uid() and cannot be pointed at a
-- different user, unlike the (ticket, user) helpers above which stay private.
create or replace function private.support_rls_can_read_ticket(p_ticket_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select private.can_access_support_ticket(p_ticket_id, auth.uid()) $$;
create or replace function private.support_rls_staff_can_handle_ticket(p_ticket_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select private.can_staff_handle_support_ticket(p_ticket_id, auth.uid()) $$;
create or replace function private.support_rls_can_read_evidence(p_evidence_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select private.can_access_support_evidence(p_evidence_id, auth.uid()) $$;
revoke all on function private.support_rls_can_read_ticket(uuid) from public, anon;
revoke all on function private.support_rls_staff_can_handle_ticket(uuid) from public, anon;
revoke all on function private.support_rls_can_read_evidence(uuid) from public, anon;
grant execute on function private.support_rls_can_read_ticket(uuid) to authenticated, service_role;
grant execute on function private.support_rls_staff_can_handle_ticket(uuid) to authenticated, service_role;
grant execute on function private.support_rls_can_read_evidence(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- RLS: clients read through policies; every write goes through the RPCs.
-- ---------------------------------------------------------------------------
alter table public.support_tickets enable row level security;
alter table public.support_tickets force row level security;
alter table public.support_ticket_messages enable row level security;
alter table public.support_ticket_messages force row level security;
alter table public.support_ticket_audit_events enable row level security;
alter table public.support_ticket_audit_events force row level security;
alter table public.support_internal_notes enable row level security;
alter table public.support_internal_notes force row level security;
alter table public.support_ticket_appeals enable row level security;
alter table public.support_ticket_appeals force row level security;
alter table public.support_backlog_alerts enable row level security;
alter table public.support_backlog_alerts force row level security;
alter table public.support_evidence_attachments enable row level security;
alter table public.support_evidence_attachments force row level security;
alter table public.support_evidence_access_events enable row level security;
alter table public.support_evidence_access_events force row level security;

revoke all on public.support_tickets, public.support_ticket_messages, public.support_ticket_audit_events,
  public.support_internal_notes, public.support_ticket_appeals, public.support_backlog_alerts,
  public.support_evidence_attachments, public.support_evidence_access_events
  from public, anon, authenticated;
grant select on public.support_tickets, public.support_ticket_messages, public.support_evidence_attachments to authenticated;
grant all on public.support_tickets, public.support_ticket_messages, public.support_ticket_audit_events,
  public.support_internal_notes, public.support_ticket_appeals, public.support_backlog_alerts,
  public.support_evidence_attachments, public.support_evidence_access_events
  to service_role;

create policy support_tickets_select_authorized on public.support_tickets
  for select to authenticated
  using (private.support_rls_can_read_ticket(id));

create policy support_ticket_messages_select_authorized on public.support_ticket_messages
  for select to authenticated
  using (
    exists (select 1 from public.support_tickets t where t.id = ticket_id and t.requester_id = (select auth.uid()) and not staff_visible_only)
    or private.support_rls_staff_can_handle_ticket(ticket_id)
  );

create policy support_evidence_select_authorized on public.support_evidence_attachments
  for select to authenticated
  using (private.support_rls_can_read_evidence(id));

-- Private evidence bucket; owners write only under their own folder.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('support-evidence', 'support-evidence', false, 4194304, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = 4194304, allowed_mime_types = array['image/jpeg'];

create policy storage_support_evidence_insert_own on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'support-evidence'
    and name ~ ('^' || (select auth.uid())::text || '/[0-9a-f-]{36}[.]jpg$')
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );
create policy storage_support_evidence_select_own on storage.objects
  for select to authenticated
  using (bucket_id = 'support-evidence' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy storage_support_evidence_delete_draft_own on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'support-evidence'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and not exists (
      select 1 from public.support_evidence_attachments evidence
      where evidence.object_path = name and evidence.status <> 'draft'
    )
  );

-- ---------------------------------------------------------------------------
-- Requester RPCs
-- ---------------------------------------------------------------------------
create or replace function public.support_get_service_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  policy public.support_operation_policies%rowtype;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select * into policy from public.support_operation_policies where singleton = true;
  return jsonb_build_object(
    'ok', true,
    'staffing_status', policy.staffing_status,
    'timezone', policy.timezone,
    'support_hours', policy.support_hours,
    'targets_are_commitments', policy.targets_are_commitments,
    'response_message', case when policy.targets_are_commitments
      then 'Published response targets are active.'
      else 'Human staffing and response times are not yet guaranteed.' end,
    'emergency_service', false
  );
end;
$$;

create or replace function public.create_support_conversation(
  p_category text,
  p_subject text,
  p_message text,
  p_source text default 'automated_support',
  p_related_job_id uuid default null,
  p_related_application_id uuid default null,
  p_related_contract_id uuid default null,
  p_related_dispute_id uuid default null,
  p_client_request_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_ticket public.support_tickets%rowtype;
  v_subject text := btrim(coalesce(p_subject, ''));
  v_message text := btrim(coalesce(p_message, ''));
  v_priority text := case when p_category in ('adult_refused_completion', 'teen_abandonment') then 'high' else 'normal' end;
  v_hash text;
begin
  if v_user_id is null or not private.support_caller_is_active(v_user_id) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_id_required');
  end if;
  if p_category is null or p_source is null or p_category not in (
    'account_sign_in', 'profile_avatar', 'verification', 'job_application', 'start_finish_pin',
    'job_cancellation', 'payment_compensation', 'adult_refused_completion', 'teen_abandonment',
    'evidence_submission', 'report_block', 'privacy_deletion', 'mort_plus_play_billing', 'other'
  ) or p_source not in ('faq', 'automated_support', 'human_support', 'email_fallback', 'payment_dispute') then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_category_or_source');
  end if;
  if char_length(v_subject) not between 4 and 120 or char_length(v_message) not between 3 and 2000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_ticket');
  end if;

  v_hash := encode(extensions.digest(convert_to(jsonb_build_array(
    p_category, v_subject, v_message, p_source, p_related_job_id, p_related_application_id,
    p_related_contract_id, p_related_dispute_id)::text, 'utf8'), 'sha256'), 'hex');

  -- Serialize duplicate submissions of the same request.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('support_create:' || v_user_id::text || ':' || p_client_request_id::text, 0));
  select * into v_ticket from public.support_tickets
  where requester_id = v_user_id and client_request_id = p_client_request_id;
  if v_ticket.id is not null then
    if v_ticket.request_sha256 is distinct from v_hash then
      return jsonb_build_object('ok', false, 'code', 'request_payload_mismatch');
    end if;
    return jsonb_build_object('ok', true, 'replayed', true, 'ticket', to_jsonb(v_ticket));
  end if;

  if not private.can_link_support_subject(v_user_id, p_related_job_id, p_related_application_id,
                                          p_related_contract_id, p_related_dispute_id) then
    return jsonb_build_object('ok', false, 'code', 'support_subject_not_authorized');
  end if;
  if not private.support_take_rate_limit(v_user_id, 'support_conversation_create', 8, 86400) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_limit_reached');
  end if;

  insert into public.support_tickets (
    requester_id, subject, category, priority, source,
    related_job_id, related_application_id, related_contract_id, related_dispute_id,
    last_user_message_at, waiting_on_party, ai_assisted, client_request_id, request_sha256
  ) values (
    v_user_id, v_subject, p_category, v_priority, p_source,
    p_related_job_id, p_related_application_id, p_related_contract_id, p_related_dispute_id,
    now(), 'staff', p_source = 'automated_support', p_client_request_id, v_hash
  ) returning * into v_ticket;
  insert into public.support_ticket_messages (ticket_id, sender_id, body, sender_kind, message_source, client_request_id)
  values (v_ticket.id, v_user_id, v_message, 'user', p_source, p_client_request_id);
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, to_status, safe_metadata)
  values (v_ticket.id, v_user_id, 'conversation_created', v_ticket.status,
          jsonb_build_object('category', p_category, 'source', p_source));
  return jsonb_build_object('ok', true, 'replayed', false, 'ticket', to_jsonb(v_ticket));
end;
$$;

create or replace function public.create_support_ticket(p_subject text, p_message text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select public.create_support_conversation('other', p_subject, p_message, 'human_support',
    null, null, null, null, gen_random_uuid())
$$;

create or replace function public.post_support_ticket_message(
  p_ticket_id uuid, p_message text, p_client_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_ticket public.support_tickets%rowtype;
  v_message public.support_ticket_messages%rowtype;
  v_body text := btrim(coalesce(p_message, ''));
begin
  if v_user_id is null or not private.support_caller_is_active(v_user_id) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if v_ticket.id is null or v_ticket.requester_id <> v_user_id then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  if p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_id_required');
  end if;
  select * into v_message from public.support_ticket_messages
  where ticket_id = v_ticket.id and sender_id = v_user_id and client_request_id = p_client_request_id;
  if v_message.id is not null then
    if v_message.body <> v_body then
      return jsonb_build_object('ok', false, 'code', 'request_payload_mismatch');
    end if;
    return jsonb_build_object('ok', true, 'replayed', true, 'message', to_jsonb(v_message));
  end if;
  if v_ticket.status = 'closed' then
    return jsonb_build_object('ok', false, 'code', 'closed_ticket_must_be_reopened');
  end if;
  if char_length(v_body) not between 1 and 2000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_message');
  end if;
  if not private.support_take_rate_limit(v_user_id, 'support_message_post', 40, 3600) then
    return jsonb_build_object('ok', false, 'code', 'support_message_limit_reached');
  end if;
  insert into public.support_ticket_messages (ticket_id, sender_id, body, sender_kind, message_source, client_request_id)
  values (v_ticket.id, v_user_id, v_body, 'user', v_ticket.source, p_client_request_id)
  returning * into v_message;
  update public.support_tickets
  set status = case when status in ('resolved', 'waiting_on_user') then 'open' else status end,
      waiting_on_party = 'staff', last_user_message_at = now()
  where id = v_ticket.id;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type)
  values (v_ticket.id, v_user_id, 'user_message_posted');
  return jsonb_build_object('ok', true, 'replayed', false, 'message', to_jsonb(v_message));
end;
$$;

create or replace function public.list_my_support_tickets()
returns setof public.support_tickets
language sql
stable
security definer
set search_path = ''
as $$
  select ticket.* from public.support_tickets ticket
  where ticket.requester_id = auth.uid()
  order by coalesce(ticket.last_staff_message_at, ticket.last_user_message_at, ticket.created_at) desc
  limit 50
$$;

create or replace function public.get_my_support_ticket_thread(p_ticket_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ticket public.support_tickets%rowtype;
  v_messages jsonb;
  v_evidence jsonb;
begin
  select * into v_ticket from public.support_tickets where id = p_ticket_id and requester_id = auth.uid();
  if v_ticket.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  select coalesce(jsonb_agg(to_jsonb(message) order by message.created_at), '[]'::jsonb) into v_messages
  from public.support_ticket_messages message
  where message.ticket_id = v_ticket.id and not message.staff_visible_only;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id, 'category', item.evidence_category, 'status', item.status,
    'review_status', item.review_status, 'created_at', item.created_at
  ) order by item.created_at), '[]'::jsonb) into v_evidence
  from public.support_evidence_attachments item
  where item.ticket_id = v_ticket.id and item.owner_id = auth.uid() and item.status <> 'deleted';
  return jsonb_build_object('ok', true, 'ticket', to_jsonb(v_ticket), 'messages', v_messages, 'evidence', v_evidence);
end;
$$;

create or replace function public.link_my_support_ticket(
  p_ticket_id uuid, p_job_id uuid default null, p_application_id uuid default null,
  p_contract_id uuid default null, p_dispute_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_ticket public.support_tickets%rowtype;
begin
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if v_user_id is null or v_ticket.id is null or v_ticket.requester_id <> v_user_id then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  -- Validate the merged result so a later link cannot pair records that are
  -- unrelated to those already on the ticket.
  if not private.can_link_support_subject(
    v_user_id,
    coalesce(p_job_id, v_ticket.related_job_id),
    coalesce(p_application_id, v_ticket.related_application_id),
    coalesce(p_contract_id, v_ticket.related_contract_id),
    coalesce(p_dispute_id, v_ticket.related_dispute_id)
  ) then
    return jsonb_build_object('ok', false, 'code', 'support_subject_not_authorized');
  end if;
  update public.support_tickets set
    related_job_id = coalesce(p_job_id, related_job_id),
    related_application_id = coalesce(p_application_id, related_application_id),
    related_contract_id = coalesce(p_contract_id, related_contract_id),
    related_dispute_id = coalesce(p_dispute_id, related_dispute_id)
  where id = v_ticket.id returning * into v_ticket;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type)
  values (v_ticket.id, v_user_id, 'authorized_subject_linked');
  return jsonb_build_object('ok', true, 'ticket', to_jsonb(v_ticket));
end;
$$;

create or replace function public.request_support_human_review(p_ticket_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ticket public.support_tickets%rowtype;
begin
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if auth.uid() is null or v_ticket.id is null or v_ticket.requester_id <> auth.uid() then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  if v_ticket.status = 'closed' then
    return jsonb_build_object('ok', false, 'code', 'closed_ticket_must_be_reopened');
  end if;
  if v_ticket.human_review_requested_at is not null and v_ticket.status = 'waiting_on_staff' then
    return jsonb_build_object('ok', true, 'replayed', true, 'ticket', to_jsonb(v_ticket), 'human_has_reviewed', v_ticket.human_reviewed);
  end if;
  update public.support_tickets
  set human_review_requested_at = coalesce(human_review_requested_at, now()),
      status = 'waiting_on_staff', waiting_on_party = 'staff'
  where id = v_ticket.id returning * into v_ticket;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, to_status)
  values (v_ticket.id, auth.uid(), 'human_review_requested', v_ticket.status);
  return jsonb_build_object('ok', true, 'replayed', false, 'ticket', to_jsonb(v_ticket), 'human_has_reviewed', false);
end;
$$;

create or replace function public.reopen_my_support_ticket(p_ticket_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ticket public.support_tickets%rowtype;
  v_old_status text;
begin
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if auth.uid() is null or v_ticket.id is null or v_ticket.requester_id <> auth.uid() then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  if v_ticket.status not in ('resolved', 'closed') or char_length(btrim(coalesce(p_reason, ''))) not between 3 and 500 then
    return jsonb_build_object('ok', false, 'code', 'ticket_not_reopenable');
  end if;
  if not private.support_take_rate_limit(auth.uid(), 'support_ticket_reopen', 5, 86400) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;
  v_old_status := v_ticket.status;
  update public.support_tickets
  set status = 'waiting_on_staff', waiting_on_party = 'staff', reopened_at = now(), closed_at = null, closed_reason = null
  where id = v_ticket.id returning * into v_ticket;
  insert into public.support_ticket_messages (ticket_id, sender_id, body, sender_kind, message_source)
  values (v_ticket.id, auth.uid(), left(btrim(p_reason), 500), 'user', 'human_support');
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, from_status, to_status)
  values (v_ticket.id, auth.uid(), 'ticket_reopened', v_old_status, v_ticket.status);
  return jsonb_build_object('ok', true, 'ticket', to_jsonb(v_ticket));
end;
$$;

create or replace function public.appeal_my_support_ticket(p_ticket_id uuid, p_reason text, p_client_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  original public.support_tickets%rowtype;
  appeal public.support_tickets%rowtype;
  request public.support_ticket_appeals%rowtype;
  reason_hash text;
begin
  if actor is null or not private.support_caller_is_active(actor) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_client_request_id is null or char_length(btrim(coalesce(p_reason, ''))) not between 10 and 1000 then
    return jsonb_build_object('ok', false, 'code', 'appeal_reason_required');
  end if;
  reason_hash := encode(extensions.digest(convert_to(btrim(p_reason), 'utf8'), 'sha256'), 'hex');
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('support_appeal:' || actor::text || ':' || p_client_request_id::text, 0));
  select * into request from public.support_ticket_appeals existing
  where existing.requester_id = actor and existing.client_request_id = p_client_request_id;
  if request.id is not null then
    if request.original_ticket_id <> p_ticket_id or request.reason_sha256 <> reason_hash then
      return jsonb_build_object('ok', false, 'code', 'request_payload_mismatch');
    end if;
    select * into appeal from public.support_tickets where id = request.appeal_ticket_id;
    return jsonb_build_object('ok', true, 'replayed', true, 'ticket', to_jsonb(appeal));
  end if;
  select * into original from public.support_tickets ticket
  where ticket.id = p_ticket_id and ticket.requester_id = actor for update;
  if original.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_found');
  end if;
  if original.status not in ('resolved', 'closed') or original.case_kind = 'appeal' then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_appealable');
  end if;
  if exists (select 1 from public.support_ticket_appeals e where e.requester_id = actor and e.original_ticket_id = original.id) then
    return jsonb_build_object('ok', false, 'code', 'support_appeal_already_exists');
  end if;
  if not private.support_take_rate_limit(actor, 'ticket_appeal', 2, 86400) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;
  insert into public.support_tickets (
    requester_id, subject, status, category, priority, source, waiting_on_party, last_user_message_at,
    queue_key, case_kind, appeal_of_ticket_id, escalation_summary
  ) values (
    actor, left('Appeal of ' || original.case_number, 120), 'waiting_on_staff', original.category,
    case when original.priority = 'urgent_safety' then 'high' else 'normal' end,
    'human_support', 'staff', now(),
    case when original.queue_key = 'trust_safety' then 'trust_safety' else 'support' end,
    'appeal', original.id,
    jsonb_build_object('source', 'user_appeal', 'original_case_number', original.case_number,
      'requires_independent_review', true, 'original_assignee_id', original.assigned_support_user_id)
  ) returning * into appeal;
  insert into public.support_ticket_messages (ticket_id, sender_id, body, sender_kind, message_source, client_request_id)
  values (appeal.id, actor, btrim(p_reason), 'user', 'human_support', p_client_request_id);
  insert into public.support_ticket_appeals (original_ticket_id, appeal_ticket_id, requester_id, client_request_id, reason_sha256)
  values (original.id, appeal.id, actor, p_client_request_id, reason_hash);
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata) values
    (original.id, actor, 'appeal_requested', jsonb_build_object('appeal_ticket_id', appeal.id)),
    (appeal.id, actor, 'appeal_created', jsonb_build_object('original_ticket_id', original.id));
  return jsonb_build_object('ok', true, 'replayed', false, 'ticket', to_jsonb(appeal));
end;
$$;

-- ---------------------------------------------------------------------------
-- Staff RPCs
-- ---------------------------------------------------------------------------
-- Independent review: the staff member who handled the original case cannot
-- claim or be assigned its appeal.
create or replace function private.support_staff_is_conflicted(p_ticket public.support_tickets, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_ticket.requester_id = p_user_id
    or (p_ticket.case_kind = 'appeal' and exists (
      select 1 from public.support_tickets original
      where original.id = p_ticket.appeal_of_ticket_id and original.assigned_support_user_id = p_user_id))
$$;
revoke all on function private.support_staff_is_conflicted(public.support_tickets, uuid) from public, anon, authenticated;
grant execute on function private.support_staff_is_conflicted(public.support_tickets, uuid) to service_role;

create or replace function public.support_staff_claim_ticket(p_ticket_id uuid, p_client_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
  claimed boolean := false;
begin
  if p_client_request_id is null
     or not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_staff_role_required');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id for update;
  if ticket.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_found');
  end if;
  if private.support_staff_is_conflicted(ticket, actor) then
    return jsonb_build_object('ok', false, 'code', 'staff_conflict_of_interest');
  end if;
  if ticket.priority = 'urgent_safety' and not private.has_support_role(actor, array['support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'safety_reviewer_required');
  end if;
  if not private.can_staff_handle_support_ticket(ticket.id, actor) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  if ticket.assigned_support_user_id is not null and ticket.assigned_support_user_id <> actor then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_already_assigned');
  end if;
  if ticket.assigned_support_user_id is null then
    update public.support_tickets set assigned_support_user_id = actor, assigned_at = now()
    where id = ticket.id returning * into ticket;
    claimed := true;
    insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
    values (ticket.id, actor, 'ticket_claimed', jsonb_build_object('request_id', p_client_request_id));
  end if;
  return jsonb_build_object('ok', true, 'replayed', not claimed, 'ticket', to_jsonb(ticket));
end;
$$;

create or replace function public.support_manager_assign_ticket(
  p_ticket_id uuid, p_assignee_id uuid, p_reason text, p_client_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
  previous_assignee uuid;
begin
  if not private.has_support_role(actor, array['support_manager']) then
    return jsonb_build_object('ok', false, 'code', 'support_manager_required');
  end if;
  if p_client_request_id is null or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 500 then
    return jsonb_build_object('ok', false, 'code', 'assignment_reason_required');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id for update;
  if ticket.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_found');
  end if;
  if private.support_staff_is_conflicted(ticket, actor) or private.support_staff_is_conflicted(ticket, p_assignee_id) then
    return jsonb_build_object('ok', false, 'code', 'staff_conflict_of_interest');
  end if;
  if ticket.priority = 'urgent_safety' then
    if not private.has_support_role(p_assignee_id, array['support_manager', 'safety_reviewer']) then
      return jsonb_build_object('ok', false, 'code', 'safety_reviewer_required');
    end if;
  elsif not private.has_support_role(p_assignee_id, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'assignee_support_role_required');
  end if;
  if ticket.assigned_support_user_id is not distinct from p_assignee_id then
    return jsonb_build_object('ok', true, 'replayed', true, 'ticket', to_jsonb(ticket));
  end if;
  previous_assignee := ticket.assigned_support_user_id;
  update public.support_tickets set assigned_support_user_id = p_assignee_id, assigned_at = now()
  where id = ticket.id returning * into ticket;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
  values (ticket.id, actor, 'ticket_assigned', jsonb_build_object(
    'previous_assignee_id', previous_assignee, 'assignee_id', p_assignee_id,
    'reason_code', 'manager_assignment', 'request_id', p_client_request_id));
  return jsonb_build_object('ok', true, 'replayed', false, 'ticket', to_jsonb(ticket));
end;
$$;

create or replace function public.support_staff_release_ticket(p_ticket_id uuid, p_reason text, p_client_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
begin
  if not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_staff_role_required');
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) not between 8 and 500 or p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'release_reason_required');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id for update;
  if ticket.id is null or ticket.assigned_support_user_id is null or (
    ticket.assigned_support_user_id <> actor and not private.has_support_role(actor, array['support_manager'])
  ) or ticket.requester_id = actor then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  update public.support_tickets set assigned_support_user_id = null, assigned_at = null
  where id = ticket.id returning * into ticket;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
  values (ticket.id, actor, 'ticket_released', jsonb_build_object('reason_code', 'staff_release', 'request_id', p_client_request_id));
  return jsonb_build_object('ok', true, 'ticket', to_jsonb(ticket));
end;
$$;

create or replace function public.support_staff_add_internal_note(
  p_ticket_id uuid, p_note_kind text, p_body text, p_client_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
  note public.support_internal_notes%rowtype;
  body_hash text;
begin
  if not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_staff_role_required');
  end if;
  if p_note_kind is null or p_note_kind not in ('case_note', 'handoff_summary', 'safety_review', 'appeal_review')
     or char_length(btrim(coalesce(p_body, ''))) not between 3 and 2000 or p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_internal_note');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id;
  if ticket.id is null or not private.can_staff_handle_support_ticket(ticket.id, actor)
     or (ticket.assigned_support_user_id is distinct from actor and not private.has_support_role(actor, array['support_manager'])) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  body_hash := encode(extensions.digest(convert_to(btrim(p_body), 'utf8'), 'sha256'), 'hex');
  select * into note from public.support_internal_notes existing
  where existing.ticket_id = ticket.id and existing.author_id = actor and existing.client_request_id = p_client_request_id;
  if note.id is not null then
    if note.body_sha256 <> body_hash or note.note_kind <> p_note_kind then
      return jsonb_build_object('ok', false, 'code', 'request_payload_mismatch');
    end if;
    return jsonb_build_object('ok', true, 'replayed', true, 'note', to_jsonb(note));
  end if;
  insert into public.support_internal_notes (ticket_id, author_id, note_kind, body, body_sha256, client_request_id)
  values (ticket.id, actor, p_note_kind, btrim(p_body), body_hash, p_client_request_id)
  on conflict (ticket_id, author_id, client_request_id) do nothing
  returning * into note;
  if note.id is null then
    select * into note from public.support_internal_notes existing
    where existing.ticket_id = ticket.id and existing.author_id = actor and existing.client_request_id = p_client_request_id;
    return jsonb_build_object('ok', true, 'replayed', true, 'note', to_jsonb(note));
  end if;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
  values (ticket.id, actor, 'internal_note_added', jsonb_build_object('note_id', note.id, 'note_kind', note.note_kind));
  return jsonb_build_object('ok', true, 'replayed', false, 'note', to_jsonb(note));
end;
$$;

create or replace function public.support_staff_post_reply(p_ticket_id uuid, p_message text, p_client_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
  message public.support_ticket_messages%rowtype;
begin
  if not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_staff_role_required');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id for update;
  if ticket.id is null or not private.can_staff_handle_support_ticket(ticket.id, actor)
     or private.support_staff_is_conflicted(ticket, actor) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  if char_length(btrim(coalesce(p_message, ''))) not between 1 and 2000 or p_client_request_id is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_message');
  end if;
  select * into message from public.support_ticket_messages existing
  where existing.ticket_id = ticket.id and existing.sender_id = actor and existing.client_request_id = p_client_request_id;
  if message.id is not null then
    if message.body <> btrim(p_message) then
      return jsonb_build_object('ok', false, 'code', 'request_payload_mismatch');
    end if;
    return jsonb_build_object('ok', true, 'replayed', true, 'message', to_jsonb(message));
  end if;
  if ticket.status = 'closed' then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_closed');
  end if;
  insert into public.support_ticket_messages (ticket_id, sender_id, body, sender_kind, message_source, client_request_id)
  values (ticket.id, actor, btrim(p_message), 'support_staff', 'human_support', p_client_request_id)
  returning * into message;
  update public.support_tickets set
    assigned_support_user_id = coalesce(assigned_support_user_id, actor),
    assigned_at = coalesce(assigned_at, now()),
    status = 'waiting_on_user', waiting_on_party = 'user',
    last_staff_message_at = now(),
    first_human_response_at = coalesce(first_human_response_at, now()),
    human_reviewed = true
  where id = ticket.id;
  update public.support_backlog_alerts set resolved_at = now() where ticket_id = ticket.id and resolved_at is null;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, from_status, to_status)
  values (ticket.id, actor, 'staff_reply_posted', ticket.status, 'waiting_on_user');
  return jsonb_build_object('ok', true, 'replayed', false, 'message', to_jsonb(message));
end;
$$;

create or replace function public.support_staff_change_status(
  p_ticket_id uuid, p_status text, p_resolution_code text default null, p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
  old_status text;
begin
  if not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_staff_role_required');
  end if;
  if p_status is null or p_status not in ('open', 'waiting_on_user', 'waiting_on_staff', 'under_review', 'resolved', 'closed') then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_status');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id for update;
  if ticket.id is null or not private.can_staff_handle_support_ticket(ticket.id, actor)
     or private.support_staff_is_conflicted(ticket, actor)
     or (ticket.assigned_support_user_id is distinct from actor and not private.has_support_role(actor, array['support_manager'])) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  if p_status in ('resolved', 'closed') and char_length(btrim(coalesce(p_reason, ''))) < 8 then
    return jsonb_build_object('ok', false, 'code', 'closure_reason_required');
  end if;
  if ticket.status = p_status then
    return jsonb_build_object('ok', true, 'replayed', true, 'ticket', to_jsonb(ticket));
  end if;
  old_status := ticket.status;
  update public.support_tickets set
    status = p_status,
    waiting_on_party = case p_status when 'waiting_on_user' then 'user' when 'waiting_on_staff' then 'staff' else 'none' end,
    resolution_code = case when p_status in ('resolved', 'closed') then left(p_resolution_code, 80) else resolution_code end,
    closed_reason = case when p_status = 'closed' then left(btrim(p_reason), 500) else closed_reason end,
    closed_at = case when p_status = 'closed' then now() else null end,
    human_reviewed = true
  where id = ticket.id returning * into ticket;
  if p_status in ('resolved', 'closed') then
    update public.support_backlog_alerts set resolved_at = now() where ticket_id = ticket.id and resolved_at is null;
  end if;
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, from_status, to_status, safe_metadata)
  values (ticket.id, actor, 'status_changed', old_status, ticket.status, jsonb_build_object('resolution_code', ticket.resolution_code));
  return jsonb_build_object('ok', true, 'replayed', false, 'ticket', to_jsonb(ticket));
end;
$$;

create or replace function public.support_staff_list_queue(
  p_status text default null, p_unassigned_only boolean default false, p_limit integer default 50
)
returns setof public.support_tickets
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
begin
  if not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return;
  end if;
  insert into public.support_action_audit (actor_id, action, authorization_basis, safe_metadata)
  values (actor, 'staff_ticket_queue_read', 'explicit_support_role', jsonb_build_object(
    'status_filter', p_status, 'unassigned_only', coalesce(p_unassigned_only, false),
    'limit', least(greatest(coalesce(p_limit, 50), 1), 100)));
  return query
  select ticket.* from public.support_tickets ticket
  where private.can_staff_handle_support_ticket(ticket.id, actor)
    and (p_status is null or ticket.status = p_status)
    and (not coalesce(p_unassigned_only, false) or ticket.assigned_support_user_id is null)
  order by
    case ticket.priority when 'urgent_safety' then 0 when 'high' then 1 when 'normal' then 2 else 3 end,
    ticket.first_response_due_at nulls last,
    coalesce(ticket.last_user_message_at, ticket.created_at)
  limit least(greatest(coalesce(p_limit, 50), 1), 100);
end;
$$;

create or replace function public.support_staff_get_ticket_thread(p_ticket_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  ticket public.support_tickets%rowtype;
  messages jsonb;
  evidence jsonb;
  notes jsonb;
  audit_history jsonb;
  trace_id uuid := gen_random_uuid();
begin
  if not private.has_support_role(actor, array['support_agent', 'support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_staff_role_required');
  end if;
  select * into ticket from public.support_tickets where id = p_ticket_id;
  if ticket.id is null or not private.can_staff_handle_support_ticket(ticket.id, actor) then
    return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized');
  end if;
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at), '[]'::jsonb)
  into messages from public.support_ticket_messages item where item.ticket_id = ticket.id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id, 'category', item.evidence_category, 'status', item.status,
    'processed_byte_size', item.processed_byte_size, 'created_at', item.created_at,
    'retention_delete_at', item.retention_delete_at, 'preservation_hold', item.preservation_hold,
    'review_status', item.review_status
  ) order by item.created_at), '[]'::jsonb)
  into evidence from public.support_evidence_attachments item where item.ticket_id = ticket.id and item.status <> 'deleted';
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id, 'author_id', item.author_id, 'note_kind', item.note_kind, 'body', item.body, 'created_at', item.created_at
  ) order by item.created_at), '[]'::jsonb)
  into notes from public.support_internal_notes item where item.ticket_id = ticket.id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id, 'event_type', item.event_type, 'actor_id', item.actor_id, 'from_status', item.from_status,
    'to_status', item.to_status, 'safe_metadata', item.safe_metadata, 'created_at', item.created_at
  ) order by item.created_at), '[]'::jsonb)
  into audit_history from public.support_ticket_audit_events item where item.ticket_id = ticket.id;
  insert into public.support_action_audit (actor_id, ticket_id, action, authorization_basis, target_type, target_id, correlation_id)
  values (actor, ticket.id, 'staff_ticket_thread_read', 'explicit_support_role', 'support_ticket', ticket.id, trace_id);
  insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
  values (ticket.id, actor, 'staff_thread_read', jsonb_build_object('correlation_id', trace_id));
  return jsonb_build_object(
    'ok', true, 'ticket', to_jsonb(ticket), 'messages', messages, 'evidence', evidence,
    'attachments', '[]'::jsonb, 'internal_notes', notes, 'audit_history', audit_history);
end;
$$;

create or replace function public.support_staff_operations_dashboard()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  policy jsonb;
  status_counts jsonb;
  priority_counts jsonb;
  active_alerts jsonb;
begin
  if not private.has_support_role(actor, array['support_manager']) then
    return jsonb_build_object('ok', false, 'code', 'support_manager_required');
  end if;
  select to_jsonb(item) - 'updated_by' into policy from public.support_operation_policies item where singleton = true;
  select coalesce(jsonb_object_agg(status, count), '{}'::jsonb) into status_counts
  from (select status, count(*)::integer count from public.support_tickets group by status) grouped;
  select coalesce(jsonb_object_agg(priority, count), '{}'::jsonb) into priority_counts
  from (select priority, count(*)::integer count from public.support_tickets group by priority) grouped;
  select coalesce(jsonb_object_agg(severity, count), '{}'::jsonb) into active_alerts
  from (select severity, count(*)::integer count from public.support_backlog_alerts where resolved_at is null group by severity) grouped;
  insert into public.support_action_audit (actor_id, action, authorization_basis)
  values (actor, 'support_operations_metrics_read', 'support_manager');
  return jsonb_build_object('ok', true, 'privacy_scope', 'aggregate_counts_only', 'policy', policy,
    'status_counts', status_counts, 'priority_counts', priority_counts, 'active_alerts', active_alerts);
end;
$$;

create or replace function public.support_process_backlog_aging(p_limit integer default 500)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  processed integer := 0;
  created integer := 0;
  inserted_count integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'supabase_admin') then
    return jsonb_build_object('ok', false, 'code', 'service_role_required');
  end if;
  with candidates as (
    select ticket.id from public.support_tickets ticket
    where ticket.status not in ('resolved', 'closed') and ticket.first_human_response_at is null
    order by ticket.first_response_due_at
    limit least(greatest(coalesce(p_limit, 500), 1), 2000)
  )
  update public.support_tickets ticket set last_aging_evaluated_at = now()
  from candidates where candidates.id = ticket.id;
  get diagnostics processed = row_count;
  insert into public.support_backlog_alerts (ticket_id, alert_type, severity, target_at, safe_metadata)
  select ticket.id, 'first_response_overdue', case when ticket.priority = 'high' then 'high' else 'warning' end,
    ticket.first_response_due_at, jsonb_build_object('priority', ticket.priority, 'queue', ticket.queue_key)
  from public.support_tickets ticket
  where ticket.status not in ('resolved', 'closed') and ticket.first_human_response_at is null
    and ticket.first_response_due_at <= now()
  on conflict (ticket_id, alert_type) where resolved_at is null do nothing;
  get diagnostics created = row_count;
  insert into public.support_backlog_alerts (ticket_id, alert_type, severity, target_at, safe_metadata)
  select ticket.id, 'urgent_escalation_overdue', 'urgent', ticket.urgent_escalation_due_at,
    jsonb_build_object('priority', ticket.priority, 'queue', ticket.queue_key)
  from public.support_tickets ticket
  where ticket.status not in ('resolved', 'closed') and ticket.first_human_response_at is null
    and ticket.priority = 'urgent_safety' and ticket.urgent_escalation_due_at <= now()
  on conflict (ticket_id, alert_type) where resolved_at is null do nothing;
  get diagnostics inserted_count = row_count;
  created := created + inserted_count;
  insert into public.support_backlog_alerts (ticket_id, alert_type, severity, target_at, safe_metadata)
  select ticket.id, 'waiting_staff_24h', 'high',
    coalesce(ticket.last_user_message_at, ticket.created_at) + interval '24 hours',
    jsonb_build_object('priority', ticket.priority, 'queue', ticket.queue_key)
  from public.support_tickets ticket
  where ticket.status in ('open', 'waiting', 'waiting_on_staff', 'under_review')
    and coalesce(ticket.last_user_message_at, ticket.created_at) <= now() - interval '24 hours'
  on conflict (ticket_id, alert_type) where resolved_at is null do nothing;
  get diagnostics inserted_count = row_count;
  created := created + inserted_count;
  update public.support_backlog_alerts alert set resolved_at = now()
  from public.support_tickets ticket
  where ticket.id = alert.ticket_id and alert.resolved_at is null
    and (ticket.first_human_response_at is not null or ticket.status in ('resolved', 'closed'));
  return jsonb_build_object('ok', true, 'tickets_evaluated', processed, 'alerts_created', created);
end;
$$;

-- ---------------------------------------------------------------------------
-- Evidence RPCs
-- ---------------------------------------------------------------------------
create or replace function public.register_support_evidence(
  p_ticket_id uuid, p_dispute_id uuid, p_evidence_category text, p_object_path text,
  p_sha256 text, p_processed_byte_size integer, p_statement text, p_client_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_evidence public.support_evidence_attachments%rowtype;
  v_count integer;
  v_mime text;
  v_size integer;
  v_statement text := nullif(left(btrim(coalesce(p_statement, '')), 2000), '');
begin
  if v_user_id is null or not private.support_caller_is_active(v_user_id) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_client_request_id is null then return jsonb_build_object('ok', false, 'code', 'request_id_required'); end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('support_evidence:' || v_user_id::text || ':' || p_client_request_id::text, 0));
  select * into v_evidence from public.support_evidence_attachments evidence
  where evidence.owner_id = v_user_id and evidence.registration_request_id = p_client_request_id;
  if found then
    if v_evidence.ticket_id is distinct from p_ticket_id
       or v_evidence.dispute_id is distinct from p_dispute_id
       or v_evidence.evidence_category <> p_evidence_category
       or v_evidence.object_path <> p_object_path
       or v_evidence.sha256 <> lower(coalesce(p_sha256, ''))
       or v_evidence.processed_byte_size <> p_processed_byte_size
       or v_evidence.statement is distinct from v_statement then
      return jsonb_build_object('ok', false, 'code', 'evidence_request_payload_mismatch');
    end if;
    return jsonb_build_object('ok', true, 'replayed', true, 'evidence', to_jsonb(v_evidence));
  end if;
  if p_ticket_id is null and p_dispute_id is null then return jsonb_build_object('ok', false, 'code', 'evidence_subject_required'); end if;
  if p_object_path is null or p_sha256 is null or p_processed_byte_size is null
     or p_object_path !~ ('^' || v_user_id::text || '/[0-9a-f-]{36}[.]jpg$')
     or lower(p_sha256) !~ '^[a-f0-9]{64}$'
     or p_processed_byte_size not between 1 and 4194304 then
    return jsonb_build_object('ok', false, 'code', 'invalid_evidence_manifest');
  end if;
  if p_evidence_category is null or p_evidence_category not in ('before_photo', 'after_photo', 'work_result', 'mort_message_screenshot', 'time_note_attachment') then
    return jsonb_build_object('ok', false, 'code', 'invalid_evidence_category');
  end if;
  if p_ticket_id is not null and not exists (
    select 1 from public.support_tickets where id = p_ticket_id and requester_id = v_user_id and status <> 'closed'
  ) then return jsonb_build_object('ok', false, 'code', 'support_ticket_not_authorized'); end if;
  if p_dispute_id is not null and not exists (
    select 1 from public.disputes d join public.job_assignments s on s.id = d.assignment_id
    where d.id = p_dispute_id and v_user_id in (s.teen_user_id, s.adult_user_id)
  ) then return jsonb_build_object('ok', false, 'code', 'payment_dispute_not_authorized'); end if;
  if p_ticket_id is not null and p_dispute_id is not null and not exists (
    select 1 from public.support_tickets where id = p_ticket_id and related_dispute_id = p_dispute_id
  ) then return jsonb_build_object('ok', false, 'code', 'ticket_dispute_link_required'); end if;
  select coalesce((metadata->>'mimetype')::text, ''), coalesce((metadata->>'size')::integer, 0)
  into v_mime, v_size
  from storage.objects where bucket_id = 'support-evidence' and name = p_object_path and owner_id = v_user_id::text;
  if coalesce(v_mime, '') <> 'image/jpeg' or coalesce(v_size, 0) <> p_processed_byte_size then
    return jsonb_build_object('ok', false, 'code', 'storage_manifest_mismatch');
  end if;
  select count(*) into v_count from public.support_evidence_attachments
  where owner_id = v_user_id and status <> 'deleted'
    and ((p_ticket_id is not null and ticket_id = p_ticket_id) or (p_dispute_id is not null and dispute_id = p_dispute_id));
  if v_count >= 8 then return jsonb_build_object('ok', false, 'code', 'evidence_attachment_limit_reached'); end if;
  insert into public.support_evidence_attachments (
    owner_id, ticket_id, dispute_id, object_path, evidence_category, statement,
    processed_byte_size, sha256, preservation_hold, registration_request_id
  ) values (
    v_user_id, p_ticket_id, p_dispute_id, p_object_path, p_evidence_category, v_statement,
    p_processed_byte_size, lower(p_sha256), p_dispute_id is not null, p_client_request_id
  ) returning * into v_evidence;
  if v_evidence.ticket_id is not null then
    insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
    values (v_evidence.ticket_id, v_user_id, 'evidence_registered', jsonb_build_object('evidence_id', v_evidence.id));
  end if;
  return jsonb_build_object('ok', true, 'replayed', false, 'evidence', to_jsonb(v_evidence));
end;
$$;

create or replace function public.submit_support_evidence(p_evidence_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_evidence public.support_evidence_attachments%rowtype;
begin
  select * into v_evidence from public.support_evidence_attachments where id = p_evidence_id for update;
  if auth.uid() is null or v_evidence.id is null or v_evidence.owner_id <> auth.uid() then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if v_evidence.status = 'deleted' then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if v_evidence.status <> 'draft' then
    return jsonb_build_object('ok', true, 'replayed', true, 'evidence', to_jsonb(v_evidence));
  end if;
  update public.support_evidence_attachments set
    status = 'submitted', review_status = 'queued', submitted_at = now(),
    preservation_hold = preservation_hold or dispute_id is not null, updated_at = now()
  where id = v_evidence.id returning * into v_evidence;
  if v_evidence.ticket_id is not null then
    update public.support_tickets set safe_attachment_count = least(8, safe_attachment_count + 1) where id = v_evidence.ticket_id;
    insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
    values (v_evidence.ticket_id, auth.uid(), 'evidence_submitted', jsonb_build_object('evidence_id', v_evidence.id));
  end if;
  return jsonb_build_object('ok', true, 'replayed', false, 'evidence', to_jsonb(v_evidence));
end;
$$;

create or replace function public.remove_draft_support_evidence(p_evidence_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_evidence public.support_evidence_attachments%rowtype;
begin
  select * into v_evidence from public.support_evidence_attachments where id = p_evidence_id for update;
  if auth.uid() is null or v_evidence.id is null or v_evidence.owner_id <> auth.uid() then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if v_evidence.status <> 'draft' or v_evidence.preservation_hold then
    return jsonb_build_object('ok', false, 'code', 'submitted_evidence_is_preserved');
  end if;
  return jsonb_build_object('ok', true, 'evidence_id', v_evidence.id, 'object_path', v_evidence.object_path,
    'storage_delete_allowed', true, 'status', v_evidence.status);
end;
$$;

create or replace function public.confirm_draft_support_evidence_removed(p_evidence_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_evidence public.support_evidence_attachments%rowtype;
begin
  select * into v_evidence from public.support_evidence_attachments where id = p_evidence_id for update;
  if auth.uid() is null or v_evidence.id is null or v_evidence.owner_id <> auth.uid() then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if v_evidence.status = 'deleted' then
    return jsonb_build_object('ok', true, 'replayed', true, 'status', 'deleted');
  end if;
  if v_evidence.status <> 'draft' or v_evidence.preservation_hold then
    return jsonb_build_object('ok', false, 'code', 'submitted_evidence_is_preserved');
  end if;
  if exists (select 1 from storage.objects where bucket_id = v_evidence.bucket_id and name = v_evidence.object_path) then
    return jsonb_build_object('ok', false, 'code', 'storage_object_still_present');
  end if;
  update public.support_evidence_attachments set status = 'deleted', updated_at = now()
  where id = v_evidence.id returning * into v_evidence;
  if v_evidence.ticket_id is not null then
    insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
    values (v_evidence.ticket_id, auth.uid(), 'draft_evidence_removed', jsonb_build_object('evidence_id', v_evidence.id));
  end if;
  return jsonb_build_object('ok', true, 'replayed', false, 'evidence_id', v_evidence.id, 'status', v_evidence.status);
end;
$$;

create or replace function public.authorize_support_evidence_url(p_evidence_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_evidence public.support_evidence_attachments%rowtype;
  v_basis text;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if not private.can_access_support_evidence(p_evidence_id, auth.uid()) then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if not private.support_take_rate_limit(auth.uid(), 'support_evidence_signed_url', 60, 3600) then
    return jsonb_build_object('ok', false, 'code', 'signed_url_rate_limited');
  end if;
  select * into v_evidence from public.support_evidence_attachments where id = p_evidence_id;
  v_basis := case
    when v_evidence.owner_id = auth.uid() then 'owner'
    when v_evidence.ticket_id is not null and private.can_staff_handle_support_ticket(v_evidence.ticket_id, auth.uid()) then 'assigned_review'
    else 'safety_review' end;
  insert into public.support_evidence_access_events (evidence_id, actor_id, access_type, authorization_basis)
  values (v_evidence.id, auth.uid(), 'signed_url_created', v_basis);
  if v_basis <> 'owner' and v_evidence.review_status in ('not_reviewed', 'queued') then
    update public.support_evidence_attachments set review_status = 'viewed', updated_at = now() where id = v_evidence.id;
  end if;
  return jsonb_build_object('ok', true, 'bucket_id', v_evidence.bucket_id, 'object_path', v_evidence.object_path, 'authorization_basis', v_basis);
end;
$$;

-- Staff preservation hold (managers and safety reviewers), audited.
create or replace function public.support_staff_set_evidence_preservation(p_evidence_id uuid, p_hold boolean, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  v_evidence public.support_evidence_attachments%rowtype;
begin
  if not private.has_support_role(actor, array['support_manager', 'safety_reviewer']) then
    return jsonb_build_object('ok', false, 'code', 'support_manager_required');
  end if;
  if p_hold is null or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 500 then
    return jsonb_build_object('ok', false, 'code', 'preservation_reason_required');
  end if;
  select * into v_evidence from public.support_evidence_attachments where id = p_evidence_id for update;
  if v_evidence.id is null or v_evidence.status = 'deleted' or v_evidence.owner_id = actor
     or not private.can_access_support_evidence(v_evidence.id, actor) then
    return jsonb_build_object('ok', false, 'code', 'evidence_not_authorized');
  end if;
  if not p_hold and v_evidence.dispute_id is not null then
    return jsonb_build_object('ok', false, 'code', 'dispute_evidence_hold_required');
  end if;
  if v_evidence.preservation_hold = p_hold then
    return jsonb_build_object('ok', true, 'replayed', true, 'evidence', to_jsonb(v_evidence));
  end if;
  update public.support_evidence_attachments set
    preservation_hold = p_hold,
    status = case when p_hold and status = 'submitted' then 'preserved' else status end,
    updated_at = now()
  where id = v_evidence.id returning * into v_evidence;
  insert into public.support_evidence_access_events (evidence_id, actor_id, access_type, authorization_basis)
  values (v_evidence.id, actor, case when p_hold then 'preservation_hold_set' else 'preservation_hold_released' end, 'support_manager_or_safety_reviewer');
  if v_evidence.ticket_id is not null then
    insert into public.support_ticket_audit_events (ticket_id, actor_id, event_type, safe_metadata)
    values (v_evidence.ticket_id, actor, case when p_hold then 'evidence_preservation_set' else 'evidence_preservation_released' end,
            jsonb_build_object('evidence_id', v_evidence.id));
  end if;
  return jsonb_build_object('ok', true, 'replayed', false, 'evidence', to_jsonb(v_evidence));
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants: authenticated callers only; anon never executes support RPCs.
-- ---------------------------------------------------------------------------
do $grants$
declare
  signature text;
begin
  foreach signature in array array[
    'public.support_get_service_status()',
    'public.create_support_conversation(text,text,text,text,uuid,uuid,uuid,uuid,uuid)',
    'public.create_support_ticket(text,text)',
    'public.post_support_ticket_message(uuid,text,uuid)',
    'public.list_my_support_tickets()',
    'public.get_my_support_ticket_thread(uuid)',
    'public.link_my_support_ticket(uuid,uuid,uuid,uuid,uuid)',
    'public.request_support_human_review(uuid)',
    'public.reopen_my_support_ticket(uuid,text)',
    'public.appeal_my_support_ticket(uuid,text,uuid)',
    'public.support_staff_claim_ticket(uuid,uuid)',
    'public.support_manager_assign_ticket(uuid,uuid,text,uuid)',
    'public.support_staff_release_ticket(uuid,text,uuid)',
    'public.support_staff_add_internal_note(uuid,text,text,uuid)',
    'public.support_staff_post_reply(uuid,text,uuid)',
    'public.support_staff_change_status(uuid,text,text,text)',
    'public.support_staff_list_queue(text,boolean,integer)',
    'public.support_staff_get_ticket_thread(uuid)',
    'public.support_staff_operations_dashboard()',
    'public.register_support_evidence(uuid,uuid,text,text,text,integer,text,uuid)',
    'public.submit_support_evidence(uuid)',
    'public.remove_draft_support_evidence(uuid)',
    'public.confirm_draft_support_evidence_removed(uuid)',
    'public.authorize_support_evidence_url(uuid)',
    'public.support_staff_set_evidence_preservation(uuid,boolean,text)'
  ] loop
    execute format('revoke all on function %s from public, anon', signature);
    execute format('grant execute on function %s to authenticated, service_role', signature);
  end loop;
end
$grants$;
revoke all on function public.support_process_backlog_aging(integer) from public, anon, authenticated;
grant execute on function public.support_process_backlog_aging(integer) to service_role;

-- Backlog aging every five minutes (pg_cron is installed in production).
do $cron$
declare
  existing_job bigint;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    select jobid into existing_job from cron.job where jobname = 'mort-support-backlog-aging' limit 1;
    if existing_job is not null then perform cron.unschedule(existing_job); end if;
    perform cron.schedule('mort-support-backlog-aging', '*/5 * * * *', 'select public.support_process_backlog_aging(500);');
  end if;
end
$cron$;

notify pgrst, 'reload schema';
