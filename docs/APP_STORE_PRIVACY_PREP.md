# App Store Privacy Preparation

Prepare final disclosures for account data, DOB/age gating, approximate location, messages, reports, proof/verification uploads, guardian links, notifications, purchase records, ads, and moderation/AI events.

Current Flutter iOS source includes `Runner/PrivacyInfo.xcprivacy`. The Google Mobile Ads SDK is compiled in. `ADS_ENABLED` defaults false. The iOS Info.plist still uses Google's sample AdMob App ID until a registered MORT iOS AdMob app ID is supplied. In-app `/legal/terms` and `/legal/privacy` load the published catalog document when one is published.

Before submission:

- Publish final privacy policy, terms, community rules, safety policy, payment disclaimer, and deletion process.
- Complete Apple privacy nutrition labels from actual production data collection.
- Confirm retention/deletion periods and guardian privacy boundaries.
- Verify camera, photo, and notification purpose strings against shipped behavior.
- Document that MORT does not process job payments or provide escrow.
- Complete legal, privacy, child/teen-safety, and App Review review.

This document is preparation, not legal certification.
