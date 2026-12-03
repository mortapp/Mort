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
