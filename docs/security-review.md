# Orbit 0.1.0 security review

**14 December 2026 · macOS desktop preview**

This historical review covers build 1. Subsequent builds added SwiftTerm, Lottie and new permission paths. See the [beta test report](qa-0.2.2-beta.1.md) for current coverage.

The review covered the Swift sources, packaging script, entitlements and local app bundle. It combined defensive source review, regression tests and desktop checks on Apple silicon. It did not include an independent audit or a full compatibility test.

## Changes verified in this preview

| Area | Controls |
| --- | --- |
| [Artwork](../Sources/Orbit/Player.swift) | Spotify requests accept only exact HTTPS image paths with hexadecimal keys on `i.scdn.co`. An ephemeral session disables cookie handling, refuses redirects and caps downloads at 4 MiB. The thumbnail decoder accepts PNG and JPEG up to 4096 pixels per side. |
| [Player control](../Sources/Orbit/Player.swift) | Apple Events use fixed player commands and bounded seek values. A late launch callback is ignored if the selected player changed. |
| [Shelf](../Sources/Orbit/Sessions.swift) | Accept absolute file URLs with a local host or no host. Reject credentials, ports, queries, fragments and embedded nulls. Limit the in-memory list to 24 distinct references. A local path may still point to a mounted volume. |
| [Shortcuts](../Sources/Orbit/Shortcuts.swift) | Recheck the selected app’s bundle ID before launch. Optional Accessibility actions require a matching running bundle path and ID, exactly one exposed item and matching process ownership. These checks do not verify a publisher’s signature. |
| [Awake](../Sources/Orbit/Sessions.swift) | Use an idle system sleep assertion with an OS timeout for timed sessions. [Lifecycle handlers](../Sources/Orbit/OrbitApp.swift) release it on sleep, power-off notification, user session deactivation and termination. |
| [Packaging](../Scripts/build.sh) | Assemble in a fresh staging directory, include only the executable, icon and metadata, enable hardened runtime and verify the signature before replacing the previous build. |

## Evidence and limits

- All six Swift Testing checks passed. They cover duration validation, release on timeout and stop, Focus independence, shortcut persistence and empty state, shelf inputs and artwork boundaries. See [test source](../Tests/OrbitTests/OrbitTests.swift).
- The desktop smoke test checked compact and expanded panels, drawer dimensions, the placement editor and cancellation of a live assertion by the sleep handler. The handler was invoked directly. No system restart, update or sleep was triggered.
- A one-minute live session appeared in the system assertion list and expired. The installed app retained a custom duration across tab changes.
- The local build passed strict signature verification, including after ZIP extraction. It uses hardened runtime and the [Apple Events entitlement](../Resources/Orbit.entitlements). App Sandbox is off. An ad hoc signature provides no verified developer identity.
- The app has no third-party package dependencies. Live player permissions, third-party Accessibility interactions and mixed-display behavior still need device testing.

## Before wider distribution

1. Test clean installations and updates on the minimum supported macOS version and the current version. Cover denied and revoked permissions, real sleep and wake, restarts, external displays and crowded menu bars.
2. Profile idle wakeups, memory and power with Instruments. Include disconnected and playing music states and long Awake sessions.
3. Evaluate sandboxing and the scope of Apple Events access. Document data use and provide clear recovery steps when permissions are denied.
4. Sign with Developer ID Application, [notarize with Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), staple the ticket and verify a downloaded build on a clean Mac. Verify update signatures before offering automatic updates.

## Placement sync addendum for 0.1.4

Automatic placement uses the macOS Accessibility permission. [MenuBarSettings.swift](../Sources/Orbit/MenuBarSettings.swift) checks the System Settings application path and process ID, matches known menu control identifiers, and looks for an exact switch title within the group containing Orbit. The app requests a single change only when the observed value differs from the target, then reads the result. A switch title is not a cryptographic app identity. Apps with identical or localized names may require manual verification.

### Two destinations in 0.1.5

[PlacementSync.swift](../Sources/Orbit/PlacementSync.swift) stores confirmed placements separately from requested changes. Moving an item to Bar requests a visible native control regardless of its earlier visibility. Orbit retains the identities of known native controls to avoid creating duplicate launchers when a lookup fails. It discards the previous visibility flags during migration. The app does not write to private macOS settings databases. Accessibility remains a broad permission. If you do not want to allow it, use the manual controls in System Settings.
