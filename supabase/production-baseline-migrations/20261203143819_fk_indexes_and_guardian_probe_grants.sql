-- ENG-10: cover the 23 foreign keys the performance advisor reported.
-- Tables are empty or unanalyzed, so these indexes protect deletes, cascades,
-- and authorization joins before launch traffic. Unused indexes elsewhere are
-- left in place: this database has not had real traffic, so "unused" is not
-- evidence they are safe to drop.
-- ENG-07: signed-in users could call two private boolean probes because PUBLIC
-- held EXECUTE and authenticated has USAGE on private. Callers are security
-- definer functions, so owner execution still works after this revoke.
-- Applied to production as migration 20261203143819. Do not replay it there.

create index if not exists job_execution_events_actor_id_idx
  on private.job_execution_events (actor_id);
create index if not exists job_execution_events_assignment_id_idx
  on private.job_execution_events (assignment_id);
create index if not exists job_execution_sessions_job_id_idx
  on private.job_execution_sessions (job_id);
create index if not exists job_pin_confirmation_requests_application_id_idx
  on private.job_pin_confirmation_requests (application_id);
create index if not exists job_private_location_access_events_actor_id_idx
  on private.job_private_location_access_events (actor_id);
do $migration$
begin
  -- The early production snapshot predates teen_trusted_contacts. The live
  -- schema has it; apply the index there without making older baselines fail.
  if to_regclass('private.teen_trusted_contacts') is not null
     and exists (
       select 1 from information_schema.columns
       where table_schema = 'private'
         and table_name = 'teen_trusted_contacts'
         and column_name = 'contact_user_id'
     ) then
    execute 'create index if not exists teen_trusted_contacts_contact_user_id_idx on private.teen_trusted_contacts (contact_user_id)';
  end if;
end
$migration$;
create index if not exists verification_provider_results_user_id_idx
  on private.verification_provider_results (user_id);

create index if not exists job_contract_acceptances_user_id_idx
  on public.job_contract_acceptances (user_id);
create index if not exists job_contract_change_acceptances_user_id_idx
  on public.job_contract_change_acceptances (user_id);
create index if not exists job_contract_change_requests_base_version_id_idx
  on public.job_contract_change_requests (base_version_id);
create index if not exists job_contract_change_requests_created_version_id_idx
  on public.job_contract_change_requests (created_version_id);
create index if not exists job_contract_change_requests_requested_by_idx
  on public.job_contract_change_requests (requested_by);
create index if not exists job_contract_versions_created_by_idx
  on public.job_contract_versions (created_by);
create index if not exists job_contracts_active_version_id_idx
  on public.job_contracts (active_version_id);
create index if not exists job_contracts_adult_id_idx
  on public.job_contracts (adult_id);
create index if not exists job_contracts_job_id_idx
  on public.job_contracts (job_id);
create index if not exists job_contracts_teen_id_idx
  on public.job_contracts (teen_id);
create index if not exists proof_uploads_reviewed_by_idx
  on public.proof_uploads (reviewed_by);
create index if not exists proof_uploads_uploaded_by_idx
  on public.proof_uploads (uploaded_by);
create index if not exists reviews_job_id_idx
  on public.reviews (job_id);
create index if not exists reviews_reviewer_id_idx
  on public.reviews (reviewer_id);
create index if not exists safety_reports_application_id_idx
  on public.safety_reports (application_id);
create index if not exists team_hustles_reviewed_by_idx
  on public.team_hustles (reviewed_by);

revoke all on function private.is_guardian_paused(uuid) from public, anon, authenticated;
revoke all on function private.is_fully_consented_guardian(uuid) from public, anon, authenticated;
grant execute on function private.is_guardian_paused(uuid) to service_role;
grant execute on function private.is_fully_consented_guardian(uuid) to service_role;
