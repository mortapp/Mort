revoke select (location_notes) on public.team_hustles from authenticated;

drop policy if exists team_hustles_select_authenticated on public.team_hustles;

create policy team_hustles_select_scoped on public.team_hustles
for select
to authenticated
using (
  poster_id = (select auth.uid())
  or private.has_staff_role(array['admin']::public.mort_role[])
  or (
    review_status = 'approved'
    and private.has_valid_identity_verification(poster_id)
    and private.is_active_user()
    and exists (
      select 1 from public.mort_release_control mrc
      where mrc.is_primary and mrc.public_marketplace_enabled and not mrc.maintenance_mode
    )
  )
);
