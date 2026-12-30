This is MORT SECURITY & TEEN SAFETY ENGINEER. This checklist is for the owner. This branch does not deploy.

# Security deployment checklist

1. Review this PR and do not merge until CI on the PR head finishes.
2. Confirm every production admin and moderator has a `private.user_roles` grant and a stored date of birth of 18 or older.
3. Apply pending production-baseline SQL only through the approved SQL-editor path, never `supabase db push`.
4. Include `20261230120000_security_teen_safety_completion.sql` and `20261230133000_ads_consent_and_onboarding_compat.sql` only after owner approval.
5. After apply, re-read `profiles` grants and confirm client roles cannot update `date_of_birth` or `guardian_setup_status`.
6. Confirm a personal-email minor cannot complete onboarding as Adult.
7. Confirm `private.safety_ping_still_visible` answers only for `auth.uid()`.
8. Leave ads, payments, identity intake, and support chat in their current fail-closed release states until their separate approvals exist.
9. Do not point preview or QA builds at `jxbnrkasktbhtiujkhay`.
10. Keep the existing Android AAB unchanged.
