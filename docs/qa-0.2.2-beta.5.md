# Orbit 0.2.2 Beta 5 verification

14 December 2026 · Apple silicon · macOS 27.2.1

- All 65 Swift tests passed. Five new checks cover offline sign-out, malformed saved credentials, file imports, saved animation validation and pausing clipboard capture. The tests use isolated preferences, sample data, a private pasteboard and simulated account responses.
- The desktop smoke test passed for panel navigation, drawer transitions, tool views and sleep cancellation. It invokes the sleep handler without putting the computer to sleep.
- The customer configuration and private beta both compiled with dependency resolution locked. The distribution script refused to package either an ad hoc customer build or the private beta for sale. No Developer ID signing identity was available. This beta is locally signed.
- The website test suite passed 19 checks at commit 4dc542d. A simulated returning customer could request a new version after the original download period. The test payment archive contained a text receipt only.

## Release checks still required

Run a signed, notarized installation and update on clean Macs. Verify denied and revoked permissions, Keychain persistence and offline sign-out across upgrades. Test Stripe, mail delivery and account recovery with controlled buyers. Check minimum-version compatibility and long-running sessions. This pass did not certify third-party dependencies or evaluate the deployed infrastructure independently.
