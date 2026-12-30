# Mobile deployment checklist

Date: 2026-12-30

Do not deploy from this branch without owner approval.

1. Review and merge only after CI on this PR is green. Cancelled or skipped jobs are not passes.
2. Apply pending production SQL only after explicit production approval, in `PENDING_PRODUCTION_APPROVAL.txt` order.
3. Confirm live catalog contains `update_my_profile`, staff moderation RPCs, and `get_my_financial_history_v2`.
4. Keep Stripe live mode off until written payment approval.
5. Build a signed Android release with the real upload key. Do not replace the existing AAB until that signed artifact is verified.
6. Complete iOS signing and device QA on macOS.
7. Run role journeys on a KVM emulator or physical device against the isolated QA project.
8. Confirm legal documents are no longer attorney-review drafts.
9. Confirm support staffing before enabling support chat.
