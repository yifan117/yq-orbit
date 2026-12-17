# Orbit 0.2.2 Beta 9 · Build 17

14 December 2026 · Apple silicon · private beta

## Mac checks

- All 75 tests passed on macOS 27.2.1 with `ORBIT_DEVICE_TESTS=1 ./Scripts/test.sh`. The hardware suite checked a 1512 × 982 display at 2× with a 32-point top inset, default audio input and output across three inputs and two outputs, battery levels, CPU, RAM and network readings.
- A real ZIP round trip reproduced an extra parent directory on single-file archives. The fix passed extraction and byte comparisons for a Unicode filename and its containing folder. Original data was preserved.
- On the installed Beta 8, System stats went from waiting to live readings. The Devices battery level agreed with macOS. The six overflow controls appeared once each and matched the hidden macOS controls. The other two controls were enabled in macOS. Orbit reported that access was required. Privacy settings were left unchanged during that run.
- On the installed Beta 9, refreshing Device Control and Data Access restored access. Moving Sound to Bar enabled Always Show in macOS and removed Sound from the drawer (five items). Moving it back disabled the native item and restored one Sound shortcut (six items). All eight placements matched System Settings, no changes were pending and both Awake assertions stayed active.
- The customer build has hardened runtime enabled. Its ad hoc signature failed Gatekeeper assessment and no ticket was stapled. No Developer ID identity was available. Do not distribute either local build to customers.
- The debug desktop smoke run passed panel attachment, tabs, detached tools, drawer interactions via the notch fallback and sleep cancellation. The extracted private archive passed checksum and signature verification. The installed Beta 9 executable matched the archive. macOS held both Awake assertions after the update.

## Checkout and accounts

- All 45 website tests passed at [35b6842](https://github.com/yifan117/orbit-website/commit/35b6842). A new integration test exercises signed webhook replay, re-authentication, delayed settlement, order confirmation, a single receipt, download bytes, Mac activation, verified suggestion routing, refund revocation and sign-out.
- A loopback browser test used the YQ UI and service handlers with simulated Stripe, storage and email. Normal, interrupted and delayed successful returns each delivered the exact test ZIP. Cancellation left no receipt or licence. Previously an expired session could offer to buy again. The deployed page now resumes confirmation after sign-in.
- Live checks verified registration mode, the owner licence record and delivery of a sign-in email requested through the Swift customer client. The message code was unavailable to automation. An earlier Stripe sandbox webhook verification record was present. No live card charge or refund was made.
- Follow-up on the installed Beta 9 restored a saved account through Keychain. A signed-out request returned HTTP 401. One authenticated test from Tools → Suggestions cleared the draft and showed a sent confirmation. The account recorded one Mac suggestion as Received with the correct email. The delivery record was marked sent with no pending retry. One matching message reached the admin address and appeared under both Orbit and Suggestions in Gmail.

## Follow-up fix after Build 17

While macOS waited for Keychain approval, a sample showed the main thread blocked in `SecItemCopyMatching`. The source now runs Keychain reads, writes and removals on a serial background queue and prevents overlapping account requests. All 77 tests passed using `Scripts/test.sh`, including the new Keychain and overlapping-request checks. The customer configuration compiled in release mode. This fix is outside the installed Build 17. Repeat the interactive Keychain prompt test on the next build.

## Release checks still required

- Complete Developer Program enrolment, issue a Developer ID Application certificate, sign the customer build, notarise, staple and run `Scripts/package-customer.sh`. Replace the blocked archive only after validation on a separate clean Mac.
- Check real buyer and free-account sign-in, email replies, refund handling, device permissions and hardware on supported macOS versions before opening sales. See [Beta 8 coverage](qa-0.2.2-beta.8.md) for the broader layout review.
