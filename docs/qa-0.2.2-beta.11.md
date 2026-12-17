# Orbit 0.2.2 Beta 11 · Build 19

14 December 2026 · Apple silicon · macOS 14 or later · Unreleased

## Desktop

- Reproduced the camera cap disappearing on 20 of 468 sampled frames during collapse. The same test passed after the fix with the cap visible in all 475 sampled frames. It tests all five tabs at two sizes and includes interrupted closes. Frame counts vary with display timing.
- The UI audit rendered 78 layouts. The desktop smoke test passed for panel positioning, tab changes, tools, detached panels, the command palette, interrupted closing, drawer interactions and simulated sleep. The system hid the additional test caret, so this run used the notch fallback.
- Both phases of the two-Mac integration run passed all 83 tests with device checks enabled. The local service used simulated purchases, one physical Mac and one simulated identity. It checked same-Mac reinstalls, offline access, logout, refusal to transfer and purchase of a second licence.

## Website and mail

- All 54 website tests passed at [4180d98](https://github.com/yifan117/orbit-website/commit/4180d98). The production deployment reported a matching licence signing key, a connected Stripe read check and a configured webhook secret. Stripe lists payments and payouts as active. No live card was charged.
- Resend verified the Orbit sending domain and reported delivery of the production simulator message from `Orbit <orbit@getorbitmac.com>`. The support inbox MX records were left in place.
- Production remained in registration mode with public checkout and downloads disabled. The simulator did not test a customer inbox. Stripe’s shared business details are independent of the Orbit sender.

## Distribution

The customer application and its extracted submission archive passed strict signature checks against the expected Apple team and bundle identifier. Hardened runtime and a secure timestamp are present. The Apple submission ZIP must never be distributed to customers.

Only stage the archive created by `Scripts/package-customer.sh` after Apple accepts the submission. Verify the stapled ticket and Gatekeeper on the extracted release and test a fresh download on another Mac before enabling sales.
