# Mobile implementation report

Date: 2026-12-30  
Branch: `cursor/flutter-mobile-integrated-completion-6c03`  
Base: PR #155 head `7d875a3a` (`cursor/mort-master-completion-7f87`)  
Client: `flutter_mort` `0.9.16+111` / `com.mortapp.mobile`

## Integrated line

PR #155 is the current integrated release line. It contains the committed PR #151 Flutter fixes (`b3e62ad1` is an ancestor), plus later staff, Stripe, school-email, and CI repairs. PR #151 itself is stale and was not updated.

Unpushed PR #151 delivery work was saved locally on `cursor/mobile-unpushed-save-6c03` (`bd4d8903`) and was not pushed. Only still-needed pieces were carried forward.

## What changed

- Profile and avatar editing now open a real editor for teen, adult, and settings routes. Saves call `update_my_profile` and send only fields that pending production SQL accepts. `goals` is no longer sent.
- Guardian invite acceptance accepts both the recovered UUID response and the structured `{ok, link_id}` response, and rejects `{ok: false}`.
- Guardian application screens stay read-only. Production requires an active mutually consented guardian link before a job that asks for guardian approval can be accepted. No separate approve/decline permission was added.
- Payment history keeps the existing server-backed screen and adds Retry after a load failure.
- Teen home nearby jobs, leaderboard, and community ranks, plus the earnings summary card, now show errors and Retry instead of disappearing.
- Staff job rejection and rating-only review approval have pending production RPCs. Review reject/remove stays refused because production reviews are constrained to `approved`.
- Participant financial history has a pending `get_my_financial_history_v2` that returns only the caller's rows and no provider identifiers.
- Theme tokens now use near-black backgrounds, charcoal surfaces, and neon green `#00FF88` for the accent and primary buttons. Safety blue is unchanged.

## Not changed

- `flutter_mort/ios` was left alone.
- Production database, live Stripe, store artifacts, and the existing Android AAB were not touched.
- Ages 13-17 and existing safety gates were not weakened.
