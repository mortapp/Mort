# Mobile blocker register

Date: 2026-12-30

| ID | Item | Classification | Owner action |
|---|---|---|---|
| M1 | Pending production SQL, including profile update, staff moderation, and financial history | BLOCKED BY EXTERNAL APPROVAL | Approve and apply pending production migrations. Until then production clients still lack those RPCs. |
| M2 | Review reject/remove | INCOMPLETE | Production review constraint allows only approved rating-only rows. Changing that would weaken a safety gate. |
| M3 | Guardian per-application approve/decline | NOT APPLICABLE | Production uses a linked-guardian acceptance gate. A new decision permission was not added. |
| M4 | Android runtime on this VM | INCOMPLETE | Provide a KVM runner or device. TCG install failed. |
| M5 | iOS build and runtime | INCOMPLETE | macOS, signing, and device evidence. |
| M6 | Release signing | BLOCKED BY EXTERNAL APPROVAL | Upload keystore and `MORT_UPLOAD_*` secrets. |
| M7 | Identity verification, live payments, push, legal | BLOCKED BY EXTERNAL APPROVAL | External launch gates remain closed. |
| M8 | Hosted Stripe E2E | BLOCKED BY EXTERNAL APPROVAL | QA secrets. Skipped CI is not a pass. |
| M9 | PR #156 QA APK config | INCOMPLETE | Not integrated here. Needed for isolated QA device journeys. |

Missing backend code that this branch added as pending SQL is engineering-complete in source and still not live. Production apply remains an owner approval, not a substitute for the missing live contract.
