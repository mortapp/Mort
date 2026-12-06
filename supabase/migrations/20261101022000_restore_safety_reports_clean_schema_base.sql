-- Restore the safety_reports relation required by the server-only report RPC.
-- Production already has this baseline table; IF NOT EXISTS leaves its rows,
-- constraints, and existing foreign keys untouched. Fresh clean-schema
-- replays create the compatible table and point application_id at the
-- generic public.applications base table (job_applications is a view there).
begin;

create table if not exists public.safety_reports (
  id uuid not null default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete restrict,
  reported_user_id uuid references public.profiles(id) on delete restrict,
  job_id uuid references public.jobs(id) on delete set null,
  message_id uuid references public.messages(id) on delete set null,
  category text not null,
  reported_category text not null default 'other_urgent_concern',
  description text not null,
  status text not null default 'open',
  severity text not null default 'normal',
  assigned_to uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  resolved_at timestamptz,
  application_id uuid references public.applications(id) on delete set null,
  target_review_id uuid,
  immediate_danger boolean not null default false,
  occurred_at timestamptz,
  location_type text,
  desired_outcome text,
  confidential_safety_feedback boolean not null default false,
  client_request_id uuid,
  constraint safety_reports_pkey primary key (id),
  constraint safety_reports_reported_category_check
    check (reported_category = any (array[
      'harassment', 'sexual_harassment', 'sexual_conduct', 'stalking', 'threats', 'assault', 'attempted_assault', 'coercion', 'kidnapping_abduction_concern', 'inappropriate_touching', 'property_damage', 'theft', 'scam', 'nonpayment', 'underpayment', 'false_accusation', 'blackmail', 'discrimination', 'hate_speech', 'intoxication', 'weapons', 'unsafe_job_conditions', 'unexpected_people', 'unexpected_location', 'off_platform_pressure', 'personal_information_request', 'repeated_unwanted_contact', 'inappropriate_images', 'child_safety_concern', 'adult_safety_concern', 'identity_mismatch', 'impersonation', 'fake_document', 'account_sharing', 'payment_threat', 'doxxing', 'other_urgent_concern', 'unsafe_meeting', 'inappropriate_content', 'privacy', 'underage_concern', 'payment', 'other'
    ]::text[])),
  constraint safety_reports_category_check
    check (category = any (array[
      'harassment','unsafe_meeting','scam','inappropriate_content',
      'privacy','underage_concern','payment','other'
    ]::text[])),
  constraint safety_reports_description_check
    check (char_length(description) >= 10 and char_length(description) <= 4000),
  constraint safety_reports_severity_check
    check (severity = any (array['low','normal','high','critical']::text[])),
  constraint safety_reports_status_check
    check (status = any (array['open','triaged','investigating','resolved','dismissed']::text[]))
);

alter table public.safety_reports enable row level security;
alter table public.safety_reports force row level security;

-- Reports are readable only by their submitter and (after the staff-role
-- helper migration) authorized moderators/admins. No client write grant.
revoke all on table public.safety_reports from public, anon, authenticated;
grant select on table public.safety_reports to authenticated;
grant all on table public.safety_reports to service_role;

create index if not exists idx_reports_status
  on public.safety_reports(status, severity, created_at);
create index if not exists idx_safety_reports_assigned
  on public.safety_reports(assigned_to);
create index if not exists idx_safety_reports_job
  on public.safety_reports(job_id);
create index if not exists idx_safety_reports_message
  on public.safety_reports(message_id);
create index if not exists idx_safety_reports_reported_user
  on public.safety_reports(reported_user_id);
create index if not exists idx_safety_reports_reporter
  on public.safety_reports(reporter_id);

commit;
