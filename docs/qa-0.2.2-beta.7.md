# Orbit 0.2.2 Beta 7 · Build 15

14 December 2026 · Apple silicon · private beta

- All 67 Swift tests passed. Both the customer and private beta configurations compiled. The feedback session is limited to the beta and debug builds.
- All 44 website tests passed at [730cf8a](https://github.com/yifan117/orbit-website/commit/730cf8a). These cover free-account suggestions, verified sender details, duplicate submissions, throttling, private history, sign-out and separation from paid access.
- An isolated browser session with simulated email and no purchases submitted an Orbit idea, read its status after reload and signed out. The live site showed the free-account invitation and rejected signed-out requests. No test message was sent to the studio.
- The private archive passed SHA-256 and strict signature checks after extraction. Customer packaging rejected the private beta as intended.

This archive is ad hoc signed. A live submission with a separate verified free account, a second Mac, Developer ID signing, notarisation and end-to-end paid delivery remain release checks.
