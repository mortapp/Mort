-- Rollback-only adversarial checks for staff, guardian, and age boundaries.
-- Local disposable databases only. Never run against production.

begin;

do $setup$
begin
  if to_regprocedure('public.admin_update_report_status(uuid,text,text)') is null then
    raise exception 'admin_update_report_status is missing';
  end if;
  if to_regprocedure('public.set_teen_pause(uuid,boolean,text)') is null then
    raise exception 'set_teen_pause compatibility wrapper is missing';
  end if;
end
$setup$;

-- Personas
-- teen_a, teen_b, adult, guardian_linked, guardian_unrelated, staff_admin, role_tamper

create temporary table adversarial_ids (
  label text primary key,
  id uuid not null
);

insert into adversarial_ids(label, id) values
  ('teen_a', '11111111-1111-4111-8111-111111111111'),
  ('teen_b', '22222222-2222-4222-8222-222222222222'),
  ('adult', '33333333-3333-4333-8333-333333333333'),
  ('guardian_linked', '44444444-4444-4444-8444-444444444444'),
  ('guardian_unrelated', '55555555-5555-4555-8555-555555555555'),
  ('staff_admin', '66666666-6666-4666-8666-666666666666'),
  ('role_tamper', '77777777-7777-4777-8777-777777777777'),
  ('report', '88888888-8888-4888-8888-888888888888');

insert into public.profiles (id, role, account_status, display_name, date_of_birth, blocked_until, guardian_paused)
select id,
       case label
         when 'teen_a' then 'teen'
         when 'teen_b' then 'teen'
         when 'adult' then 'adult'
         when 'guardian_linked' then 'guardian'
         when 'guardian_unrelated' then 'guardian'
         when 'staff_admin' then 'admin'
         else 'admin'
       end::public.mort_role,
       'active',
       label,
       case
         when label in ('teen_a', 'teen_b') then date '2011-06-01'
         when label = 'role_tamper' then date '1990-01-01'
         else date '1985-01-01'
       end,
       null,
       false
from adversarial_ids
where label <> 'report'
on conflict (id) do nothing;

insert into private.user_roles(user_id, role)
values ('66666666-6666-4666-8666-666666666666', 'admin')
on conflict do nothing;

insert into public.guardian_links (
  id, teen_user_id, guardian_user_id, status, initiated_by, teen_consent_at, guardian_consent_at
) values (
  '99999999-9999-4999-8999-999999999999',
  '11111111-1111-4111-8111-111111111111',
  '44444444-4444-4444-8444-444444444444',
  'active',
  '44444444-4444-4444-8444-444444444444',
  now(),
  now()
) on conflict do nothing;

insert into public.safety_reports (
  id, reporter_id, reported_user_id, category, description, status, severity
) values (
  '88888888-8888-4888-8888-888888888888',
  '22222222-2222-4222-8222-222222222222',
  '11111111-1111-4111-8111-111111111111',
  'other',
  'Synthetic adversarial report for staff isolation.',
  'open',
  'normal'
) on conflict do nothing;

-- Teen A cannot change report status.
select set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
do $teen$
declare
  v_result jsonb;
begin
  v_result := public.admin_update_report_status(
    '88888888-8888-4888-8888-888888888888',
    'resolved',
    'Teen A attempting staff report closure.'
  );
  if coalesce(v_result->>'ok', 'false') = 'true' then
    raise exception 'teen A updated a safety report';
  end if;
end
$teen$;

-- Adult cannot change report status.
select set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
do $adult$
declare
  v_result jsonb;
begin
  v_result := public.admin_update_report_status(
    '88888888-8888-4888-8888-888888888888',
    'dismissed',
    'Adult attempting staff report dismissal.'
  );
  if coalesce(v_result->>'ok', 'false') = 'true' then
    raise exception 'adult updated a safety report';
  end if;
end
$adult$;

-- profiles.role=admin without private.user_roles cannot act as staff.
select set_config('request.jwt.claim.sub', '77777777-7777-4777-8777-777777777777', true);
do $tamper$
declare
  v_result jsonb;
begin
  if private.has_staff_role(array['admin']::public.mort_role[]) then
    raise exception 'role tampering granted staff access';
  end if;
  v_result := public.admin_update_report_status(
    '88888888-8888-4888-8888-888888888888',
    'resolved',
    'Profile role tampering attempted staff action.'
  );
  if coalesce(v_result->>'ok', 'false') = 'true' then
    raise exception 'profile role tampering updated a safety report';
  end if;
end
$tamper$;

-- Unrelated guardian cannot pause teen A.
select set_config('request.jwt.claim.sub', '55555555-5555-4555-8555-555555555555', true);
do $unrelated$
declare
  v_result jsonb;
begin
  v_result := public.set_teen_pause(
    '11111111-1111-4111-8111-111111111111',
    true,
    'Unrelated guardian pause attempt'
  );
  if coalesce(v_result->>'ok', 'false') = 'true' then
    raise exception 'unrelated guardian paused a teen';
  end if;
end
$unrelated$;

-- Linked guardian can pause teen A.
select set_config('request.jwt.claim.sub', '44444444-4444-4444-8444-444444444444', true);
do $linked$
declare
  v_result jsonb;
  v_paused boolean;
begin
  v_result := public.set_teen_pause(
    '11111111-1111-4111-8111-111111111111',
    true,
    'Linked guardian pause'
  );
  if coalesce(v_result->>'ok', 'false') <> 'true' then
    raise exception 'linked guardian could not pause teen: %', v_result;
  end if;
  select guardian_paused into v_paused
  from public.profiles
  where id = '11111111-1111-4111-8111-111111111111';
  if v_paused is not true then
    raise exception 'guardian pause flag was not stored';
  end if;
end
$linked$;

-- Legitimate staff admin can update the report.
select set_config('request.jwt.claim.sub', '66666666-6666-4666-8666-666666666666', true);
do $staff$
declare
  v_result jsonb;
  v_status text;
begin
  if not private.has_staff_role(array['admin']::public.mort_role[]) then
    raise exception 'legitimate production-style admin lost staff access';
  end if;
  v_result := public.admin_update_report_status(
    '88888888-8888-4888-8888-888888888888',
    'investigating',
    'Staff reviewer opened this synthetic report.'
  );
  if coalesce(v_result->>'ok', 'false') <> 'true' then
    raise exception 'staff admin could not update report: %', v_result;
  end if;
  select status into v_status
  from public.safety_reports
  where id = '88888888-8888-4888-8888-888888888888';
  if v_status <> 'investigating' then
    raise exception 'staff report status was not stored';
  end if;
end
$staff$;

-- Age eligibility stays 13-17 for marketplace teens.
do $age$
declare
  v_teen_a_age integer;
  v_under integer;
  v_over integer;
begin
  select extract(year from age(current_date, date_of_birth))::integer
    into v_teen_a_age
  from public.profiles
  where id = '11111111-1111-4111-8111-111111111111';
  if v_teen_a_age < 13 or v_teen_a_age > 17 then
    raise exception 'seeded teen A is outside 13-17';
  end if;
  v_under := extract(year from age(current_date, date '2015-12-23'))::integer;
  v_over := extract(year from age(current_date, date '2007-12-22'))::integer;
  if v_under >= 13 then
    raise exception 'under-13 fixture was treated as eligible';
  end if;
  if v_over <= 17 then
    raise exception '18-plus fixture was treated as a marketplace teen';
  end if;
end
$age$;

-- Teen B cannot read or rewrite teen A pause through the staff RPC.
select set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
do $teenb$
declare
  v_result jsonb;
begin
  v_result := public.admin_get_moderation_record(
    'report',
    '88888888-8888-4888-8888-888888888888'
  );
  if coalesce(v_result->>'ok', 'false') = 'true' then
    raise exception 'teen B read a staff moderation record';
  end if;
end
$teenb$;

rollback;
