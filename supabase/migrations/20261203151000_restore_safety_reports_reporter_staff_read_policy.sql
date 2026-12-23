-- Keep report contents private to the reporter and active staff reviewers.
-- This is ordered after 20261203150000_harden_staff_role_active_status.sql,
-- which supplies the caller-bound private.has_staff_role() helper.
begin;

drop policy if exists reports_select_reporter_or_staff
  on public.safety_reports;

create policy reports_select_reporter_or_staff
  on public.safety_reports
  for select
  to authenticated
  using (
    reporter_id = (select auth.uid())
    or (select private.has_staff_role(
      array['admin'::public.mort_role, 'moderator'::public.mort_role]
    ))
  );

commit;
