-- Compatibility enum required by the historical identity/onboarding
-- migration chain. Keep it separate from profiles.role: the generic app
-- schema uses public.user_role, while the production staff/verification
-- contracts use public.mort_role. This must precede 20260730110000 and
-- 20260730111500; it does not alter any user/profile data or column types.
do $bootstrap$
begin
  if to_regtype('public.mort_role') is null then
    create type public.mort_role as enum (
      'pending',
      'teen',
      'adult',
      'admin',
      'moderator',
      'guardian'
    );
  end if;
end;
$bootstrap$;

-- These production enums are referenced by later identity, marketplace,
-- verification and application migrations. The generic initial schema uses
-- unrelated app enums, so provide the exact production labels for clean
-- replay without changing existing profile/job/application columns.
do $production_enums$
begin
  if to_regtype('public.mort_job_status') is null then
    create type public.mort_job_status as enum (
      'draft',
      'open',
      'paused',
      'filled',
      'in_progress',
      'completed',
      'cancelled',
      'under_review'
    );
  end if;

  if to_regtype('public.mort_verification_status') is null then
    create type public.mort_verification_status as enum (
      'not_started',
      'pending',
      'verified',
      'rejected',
      'expired',
      'needs_review'
    );
  end if;

  if to_regtype('public.mort_application_status') is null then
    create type public.mort_application_status as enum (
      'submitted',
      'withdrawn',
      'shortlisted',
      'accepted',
      'rejected',
      'cancelled'
    );
  end if;
end;
$production_enums$;
