# Mobile rollback plan

Date: 2026-12-30

## App binary

If a closed-test build regresses, stop distributing that build and reinstall the previously accepted artifact. Do not overwrite the existing production AAB as part of rollback.

## Source

Revert this PR's commits on `cursor/flutter-mobile-integrated-completion-6c03`. The base line remains PR #155 `7d875a3a`.

## Database

The new SQL is pending and must not be applied without approval. If it is later applied:

- `admin_moderate_job`, `admin_moderate_review`, and `get_my_financial_history_v2` are additive functions. Rollback is to revoke execute and leave tables unchanged.
- Job rejection writes `cancelled` and an audit row. Those row changes are not automatically undone by dropping the function. Restore a specific job only from an audited owner decision.
- Do not drop review constraints or guardian-link checks as part of rollback.

## Theme

Accent rollback is a token revert in `mort_colors.dart` and the primary button color. No data migration is involved.
