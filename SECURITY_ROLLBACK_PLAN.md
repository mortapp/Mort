This is MORT SECURITY & TEEN SAFETY ENGINEER. This rollback plan covers the source changes on this branch. Production was not changed.

# Security rollback plan

## Before any production apply

Revert the pull request commits on `cursor/security-teen-safety-0509`. PR #155 remains the previous integration head.

## After a future owner-approved production apply

Do not drop columns or disable RLS. Roll forward with a new migration that:

1. Restores the previous `protect_profile_eligibility_fields()` body only if a server writer is proven to require the old GUC path. Do not restore the client GUC bypass.
2. Restores the previous profile UPDATE grants only for columns the clients must write.
3. Restores the previous `has_staff_role` body only after confirming no minor holds a staff grant.
4. Does not reintroduce minor-to-Adult transfer.

Keep a catalog snapshot before apply. If onboarding fails after apply, disable the new onboarding compatibility only after confirming the live function body.
