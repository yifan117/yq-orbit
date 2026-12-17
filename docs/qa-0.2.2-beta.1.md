# Orbit 0.2.2 Beta 1 test report

**Build 9 · 14 December 2026 · macOS 27.2.1 · Apple M2 Pro · Swift 6.3**

The installed app passed the core desktop checks. The privacy handoff reached the correct pane, but refreshing the existing approval requires local authentication. End-to-end menu bar sync remains unverified for this build.

## Responsiveness

| Warm layout work | 0.2.1 | 0.2.2 Beta 1 |
| --- | ---: | ---: |
| Median, all tabs | 11.1 ms | 6.8 ms |
| 95th percentile, all tabs | 36.4 ms | 16.3 ms |
| Slowest request | 39.1 ms | 18.6 ms |
| Mean, full Shelf | 36.4 ms | 10.1 ms |

Two alternating runs per build used the same local debug harness on the same Mac. The baseline was commit `500bcda` with the measurement harness added. Each run cycled through five tabs, discarded ten warm-up requests and kept 50 samples. Shelf held 24 synthetic paths. Each column pools 100 samples, including 20 for Shelf. The 95th percentile uses nearest rank.

Timing starts at tab assignment and ends after sizing, laying out and requesting window display. This measures synchronous work. It excludes animation duration, compositor presentation and external app response time. A slow player can still delay an Apple Events request.

With the installed release build collapsed and indefinite Awake active, CPU time advanced by about 0.01 seconds over 30 seconds. Resident memory stayed at about 119 MiB in seven samples. This short idle observation cannot establish battery impact or long-term memory use.

## Coverage

- **Regression suite.** All 48 tests in six suites passed on three consecutive runs. An earlier run exposed a test that assumed a fixed 330 ms delay. It now waits for the permission handoff with a bounded timeout.
- **Geometry.** 7,680 panel cases and 864 drawer placements covered eight synthetic sizes from 512 × 384 to 3840 × 2160, portrait orientation, three screen origins, notch and menu heights, size boundaries and all five tabs.
- **Interaction models.** 322,102 five-event caret sequences with hover enabled and disabled, 250 three-tab sequences with and without Reduce Motion, and all 256 saved arrangements of eight menu items. These checks simulate state transitions, without changing system settings.
- **Rendering.** 74 native view captures covered the five tabs, 24 tool pages at both default and maximum sizes, small-screen constraints, long labels, a full Shelf, multi-day Awake, pending moves and access help. Direct-action tools were rendered without triggering captures or file selection.
- **Desktop smoke test.** Tested a 1512 × 982 point built-in display, a 249 × 32 compact panel, a centered expansion, all tool views, detaching and closing each tab, hover crossings, click and fade reversals, and the sleep handler. The test invoked the handler directly.
- **Installed beta.** Checked the version label, indefinite Awake and its macOS assertion, keyboard activation with Control–Option–K, a CPU search, live System stats, returning to the grid, pending placement persistence and the Allow access handoff.
- **File events and packaging.** Used a temporary folder for a real file event and fixtures for partial downloads and screenshot filtering. Verified the release signature before and after ZIP extraction, compared extracted files and checked the SHA-256 digest.

## Before wider testing

1. Refresh approval for the installed copy using local authentication. Verify a supported icon in both directions, including after relaunch, and confirm revocation leaves the last verified placement intact.
2. Exercise display hot-plugging, multiple monitors, Spaces, full screen, large text and the oldest supported OS on physical hardware.
3. Test live Music and Spotify automation, calls, camera, capture, protected data access, external devices, sleep, restart and update cycles with a tester present. No live calls, system restarts or permission grants were part of this pass.
4. Profile frame presentation, energy use and sustained memory with Instruments. Repeat with a busy player and large folders. Review the expanded permissions and package dependencies before Developer ID signing and notarization.

## Repeat locally

Run `./Scripts/test.sh`, then use the [desktop commands](../README.md#development-checks) in a logged-in session. The [layout harness](../Sources/Orbit/LayoutAudit.swift) writes local PNGs to `.build/layout-audit`. The [matrix tests](../Tests/OrbitTests/BetaMatrixTests.swift) describe the exact simulated cases. Only the curated sample screenshots belong in version control.
