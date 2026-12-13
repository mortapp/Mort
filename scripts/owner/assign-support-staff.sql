-- MORT support staffing assignment (A1). OWNER ACTION — run in the Supabase
-- SQL editor for production (jxbnrkasktbhtiujkhay) only after the staffing
-- sign-off in docs/release/MORT_OWNER_ACTIONS_2026-12-13.md is complete.
--
-- Each person must already have a MORT account (signed up, email confirmed).
-- Replace the four emails below. The assigning admin must be a different
-- person from every assignee (enforced by support_staff_not_self_assigned).
--
-- This does NOT turn on the support chatbot. The 13 support functions keep
-- returning 503 support_temporarily_unavailable until SUPPORT_SCHEMA_READY is
-- set as a separate, explicitly authorized step.

begin;

with input(email, role_key) as (
  values
    ('REPLACE-support-manager@example.com', 'support_manager'),
    ('REPLACE-support-agent@example.com',   'support_agent'),
    ('REPLACE-safety-reviewer@example.com', 'safety_reviewer')
),
assigner as (
  select u.id
  from auth.users u
  join private.user_roles r on r.user_id = u.id and r.role::text = 'admin'
  where lower(u.email) = lower('REPLACE-assigning-admin@example.com')
),
resolved as (
  select i.role_key, u.id as user_id, i.email
  from input i
  left join auth.users u on lower(u.email) = lower(i.email)
)
select
  case
    when (select count(*) from assigner) <> 1 then 'ERROR: assigning admin not found or not an admin'
    when exists (select 1 from resolved where user_id is null) then
      'ERROR: no account for ' || (select string_agg(email, ', ') from resolved where user_id is null)
    when exists (select 1 from resolved r, assigner a where r.user_id = a.id) then 'ERROR: assigner cannot assign themselves'
    else 'OK: ready to insert'
  end as preflight;

-- If preflight said OK, run the insert below. Otherwise: rollback;
insert into private.support_staff_assignments (user_id, role_key, assigned_by, reason, expires_at)
select u.id, i.role_key, a.id,
       'A1 staffing sign-off 2026-12; trained on support runbook',
       now() + interval '180 days'
from (values
    ('REPLACE-support-manager@example.com', 'support_manager'),
    ('REPLACE-support-agent@example.com',   'support_agent'),
    ('REPLACE-safety-reviewer@example.com', 'safety_reviewer')
  ) as i(email, role_key)
join auth.users u on lower(u.email) = lower(i.email)
cross join (
  select u.id from auth.users u
  join private.user_roles r on r.user_id = u.id and r.role::text = 'admin'
  where lower(u.email) = lower('REPLACE-assigning-admin@example.com')
) a
where not exists (
  select 1 from private.support_staff_assignments s
  where s.user_id = u.id and s.role_key = i.role_key and s.revoked_at is null
    and (s.expires_at is null or s.expires_at > now())
)
returning role_key, user_id, expires_at;

-- Verify exactly one active assignment per role, then commit.
select role_key, count(*) as active
from private.support_staff_assignments
where revoked_at is null and (expires_at is null or expires_at > now())
group by role_key order by role_key;

commit;
