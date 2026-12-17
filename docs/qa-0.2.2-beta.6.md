# Orbit 0.2.2 Beta 6 · Build 14

14 December 2026 · Apple silicon · private beta

## Verified

- All 66 Swift tests passed across 10 suites. The client targets the YQ API with the Orbit product ID and uses a session without a shared browser cookie jar.
- Customer and private beta configurations compiled. The private archive passed SHA-256 verification and strict code signature validation after extraction. The customer packaging script refused the private build.
- All 36 website tests passed at [082083d](https://github.com/yifan117/orbit-website/commit/082083d), including separate app entitlements, checkout, session handling and suggestions.
- Production delivered the YQ email code to the studio inbox. A separate test identity verified the Supabase profile flow. Browser checks used a simulated purchase for the library, receipt, devices and suggestions.

## Before public distribution

This archive uses ad hoc signing. No real payment was made. The live inbox check stopped at delivery. Verify the complete sign-in flow in a browser and on a second Mac with a licensed test account, including remote revocation. Confirm the customer build passes Developer ID signing, notarisation and Gatekeeper checks. Verify the delivered archive and payment flow before opening sales.
