-- Complete the production assignments_select_parties policy after the
-- private active-staff helper is installed. The earlier compatibility
-- migration intentionally creates only participant access because the
-- helper does not exist yet in the generic migration chain.

begin;

drop policy if exists assignments_select_parties on public.job_assignments;
create policy assignments_select_parties
on public.job_assignments
for select
to authenticated
using (
  teen_user_id = (select auth.uid())
  or adult_user_id = (select auth.uid())
  or private.has_staff_role(
    array['admin', 'moderator']::public.mort_role[]
  )
);

commit;
