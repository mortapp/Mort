> RECOMMENDED - ADULT ACCOUNT OWNER MUST CONFIRM

| Console field | Recommended answer | Evidence | Owner confirmation | Risk if incorrect |
|---|---|---|---|---|
| Contains ads | Declare from the exact uploaded build | `google_mobile_ads` is bundled; `ADS_ENABLED` defaults false; Android AD_ID permission is removed | [ ] | Incorrect ads label |
| Teen / under-18 ads | Rewarded ads denied | Client and `get_ad_eligibility` deny rewarded ads for minors and unknown age | [ ] | Teen ads restriction loosened |
| iOS AdMob App ID | Not ready for store submission | Info.plist still carries Google's sample App ID because no registered iOS AdMob app ID is in source; release verifier rejects the sample ID | [ ] | Sample ID in a submitted archive |
