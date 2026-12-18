# Capability parity review · integration candidate

**Historical comparison.** The current companion offers 68 tools. The 13 entries from `notch` through `notchMascot` below describe the original integration. Orbit now owns the panel. The separate editor, tours and activation paths have been retired. Remaining shared implementation code does not imply those extensions are available.

Reviewed 17 December 2026 against https://vorssaint.com/ and the upstream feature catalog at revision `72f0b57494a87af5ddb699ee44ff2af1a16697eb`.

The source catalog has **81 modules**, including capabilities not listed individually on the homepage. Orbit Beta 14 has 3 broad equivalents, 27 partial equivalents and 51 missing equivalents at this granularity. Presence is a source comparison, not proof of identical behavior.

The original integration retained the GPL module source in `Utilities/`, with its original notices and codec licences. YQ identity, art, bundle ids, signing team, support links and update ownership are separate. Modules run in a companion process only after an explicit open. First run has no enabled utilities. Availability removes disabled features from surfaces and tears down their services. Users grant this app its own optional permissions.

Do not advertise complete tested parity. Deterministic tests, interactive checks, permission-limited behavior and hardware/provider field validation are distinct. Hosted capture links need a separately reviewed YQ backend and are disabled before any upload. Feedback uses the existing signed-in suggestion page. Face unlock is excluded; there is no such feature in the imported catalog.

## Beta 14 comparison

| Module | Beta 14 | Native evidence / difference | Candidate |
| --- | --- | --- | --- |
| `switcher` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `dockPreview` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `dockClick` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `windowMaximizer` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `windowLayout` | Partial | `Sources/Orbit/SystemTools.swift` — TileView: three tile actions | Imported; see validation below |
| `autoQuit` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `spacesOrder` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `scrollInverter` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `scrollHorizontal` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `scrollZoom` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `focusFollowsMouse` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `smoothScroll` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `linearScroll` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `scrollSpeed` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `mouseAcceleration` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `mouseNavigation` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `mouseButtonShortcuts` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `middleClick` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `mouseClickDebounce` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `keyboardDebounce` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `textSnippets` | Partial | `Sources/Orbit/Tools.swift` — Saved snippets; no automatic trigger expansion | Imported; see validation below |
| `superKey` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `quitWindowProtection` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `clipboardHistory` | Partial | `Sources/Orbit/Clipboard.swift` — Local clipboard history; smaller content and retention controls | Imported; see validation below |
| `pastePlain` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `finderCutPaste` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `finderRename` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `finderNewFile` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `shelf` | Partial | `Sources/Orbit/FileTools.swift` — Persistent file shelf; no near-pointer text/link shelf | Imported; see validation below |
| `urlCleaner` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `diskImageInstaller` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `mixer` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `soundOutputSwitcher` | Partial | `Sources/Orbit/SystemTools.swift` — Select outputs; no global cycling shortcut | Imported; see validation below |
| `audioPriority` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `micMute` | Partial | `Sources/Orbit/SystemTools.swift` — Hardware mute controls; device support varies | Imported; see validation below |
| `musicBlock` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `keepAwake` | Partial | `Sources/Orbit/Sessions.swift` — Timed/indefinite idle-sleep assertions; fewer conditions | Imported; see validation below |
| `brightness` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `extraBrightness` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `bluetoothSleep` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `quickLauncher` | Partial | `Sources/Orbit/Productivity.swift` — App launcher; fewer palette actions | Imported; see validation below |
| `quickToggles` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `quitApps` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `colorPicker` | Partial | `Sources/Orbit/FileTools.swift` — Screen color sampling; fewer output formats | Imported; see validation below |
| `screenOCR` | Partial | `Sources/Orbit/Clipboard.swift` — Copied-image OCR; no shared area selector or QR shortcut | Imported; see validation below |
| `cleaningMode` | Partial | `Sources/Orbit/Desktop.swift` — Keyboard cleaning mode | Imported; see validation below |
| `mediaTools` | Partial | `Sources/Orbit/MediaTools.swift` — Image conversion, GIF and ZIP workflows | Imported; see validation below |
| `cleaner` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `uninstaller` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `homebrew` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `appUpdates` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `screenshot` | Partial | `Sources/Orbit/FileTools.swift` — Area capture; no full annotation or recording editor | Imported; see validation below |
| `cameraPreview` | Present | `Sources/Orbit/Productivity.swift` — Live mirror with explicit camera permission | Imported; see validation below |
| `radialMenu` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `scratchpad` | Partial | `Sources/Orbit/Tools.swift` — Persistent note; no tabbed Markdown scratchpads | Imported; see validation below |
| `commandBar` | Partial | `Sources/Orbit/Tools.swift` — Search tools, tabs and snippets | Imported; see validation below |
| `screenRecorder` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `wallpaper` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `killProcess` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `portManager` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `notch` | Present | `Sources/Orbit/Island.swift` — Notch UI, detached panels and hover/click controls | Imported; see validation below |
| `notchCalendar` | Partial | `Sources/Orbit/Productivity.swift` — Upcoming events; no full month browser | Imported; see validation below |
| `notchNotifications` | Partial | `Sources/Orbit/Alerts.swift` — Orbit-generated alerts; no complete system-notification bridge | Imported; see validation below |
| `notchGestures` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `notchTimer` | Present | `Sources/Orbit/Sessions.swift` — Focus, breaks and stopwatch | Imported; see validation below |
| `notchAccessories` | Partial | `Sources/Orbit/Alerts.swift` — Connection/battery alerts; device coverage varies | Imported; see validation below |
| `notchLyrics` | Partial | `Sources/Orbit/MediaTools.swift` — User-selected local LRC; no online lookup | Imported; see validation below |
| `notchQueue` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `notchLiveEqualizer` | Partial | `Sources/Orbit/MediaTools.swift` — System-audio visualizer; provider source differs | Imported; see validation below |
| `notchDownloads` | Partial | `Sources/Orbit/FolderMonitor.swift` — Folder monitoring and optional Shelf additions | Imported; see validation below |
| `notchAgents` | Partial | `Sources/Orbit/Usage.swift` — Local usage-file imports; no full live account/agent state | Imported; see validation below |
| `notchWatch` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `notchMascot` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `monitorCPU` | Partial | `Sources/Orbit/SystemTools.swift` — CPU load; no full temperature/history detail | Imported; see validation below |
| `monitorGPU` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `monitorMemory` | Partial | `Sources/Orbit/SystemTools.swift` — Memory use; fewer pressure/history controls | Imported; see validation below |
| `monitorNetwork` | Partial | `Sources/Orbit/SystemTools.swift` — Network rates; no speed test or full traffic history | Imported; see validation below |
| `monitorDisk` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |
| `monitorPower` | Partial | `Sources/Orbit/SystemTools.swift` — Battery/device information; fewer sensors | Imported; see validation below |
| `connectedDevices` | Partial | `Sources/Orbit/SystemTools.swift` — Devices view; fewer metrics | Imported; see validation below |
| `fanControl` | Missing | No equivalent in Orbit Beta 14 | Imported; see validation below |

## Validation

- Orbit regression suite: 97 tests passed after adding the companion bridge.
- Companion release build and protected-helper self-test passed. Runtime catalogue export contains all 81 unique source feature ids. The first full deterministic run checked 148,861 assertions and found seven inherited expectations tied to upstream branding, release history and automatic feature choices. Those contracts were updated for YQ; affected suites passed 7,258 assertions, and opt-in/preferences suites passed 2,292. The final full run passed **148,862 assertions**; preference cleanup, Space-uninstall isolation, Finder-extension uninstall isolation and developer-install isolation checks also passed.
- Actual accessibility hooks, input remapping and broad screen capture require separate Orbit Utilities approval; no permission was inherited from Orbit or silently granted.
- Per-app audio, external monitor hardware control, XDR headroom, fans, clamshell behavior, peripherals, provider queues/lyrics, AI-account limits and app-update installations need targeted field checks.
- Do not run cache cleanup, uninstall tools, package upgrades, process termination or fan overrides on the personal Mac just to produce a green result. Use disposable fixture targets first.
- Candidate branch does not change the public Beta 14 feed, site feature claims or installed Orbit app.

## Interactive candidate checks

- Actual first launch showed 0 of 81 installed, without a permission grant.
- Installed Port Manager from the feature chooser; its navigation page appeared and displayed real local listening ports. Filtering by an observed port selected the expected process row. No process was stopped.
- Uninstalled Port Manager; its navigation entry disappeared and an explicit restart cleared retained code. Restart showed 0 of 81 installed.
- Installed it again and quit/reopened; the explicit selection persisted at 1 of 81. The user then began browsing the preview, so further UI input was paused.
- The companion does not fully reclaim already loaded code until an explicit restart after feature removal. It removes the feature surfaces and stops work first. Do not describe this as immediate full memory unloading.
- At-rest snapshot while Support was open: 0.0 percent reported CPU and about 157 MB resident memory. This is a short observation, not a sustained performance benchmark. Orbit does not launch the companion automatically.
- The candidate app bundle is about 112 MB with the companion. The core build remains optional without it.
- Interactive island handoff, privileged fan overrides, broad input hooks and provider/hardware integrations remain unverified. No permissions were silently granted.

## Candidate artifact

Unreleased Orbit 0.2.5 Beta 15 · Build 24, with optional Orbit Utilities 0.1.0-beta.1. The public feed remains Beta 14 and the installed Orbit app was not replaced.

- Release build: passed, with no new Orbit compiler warnings.
- Developer ID and nested signatures: verified for team `3DGB376AF8`.
- Apple notarization: `93f04ad2-f3f1-45f1-8f82-e09ab2fdeae1`, Accepted. Stapled ticket and Gatekeeper accepted.
- ZIP: `.build/utilities-candidate-fixed/orbit-mac.zip` (about 34 MB compressed).
- SHA-256: `4cfff0fa7cef3125787ad361e77e9ba187055e30d591d27666e721867b538954`.
- Source-export secret scan: no findings after documenting a synthetic redaction-test token and the legacy public verification key.

Passing tests and notarization do not replace the listed permission, hardware and provider field checks. All module implementations are copied into the candidate source; complete customer-facing feature parity is not yet claimed.

### Final UI follow-up

The managed companion now explains that Orbit owns updates instead of displaying independent update switches. The unused upstream showcase loader is disabled. The Orbit capability browser scrolls as a whole to stay accessible in compact panels. An alternate staging path preserves the preview the user is currently browsing. The final updates/settings rerun passed 2,816 assertions; the new candidate was independently signed, notarized, stapled and passed Gatekeeper and distribution-policy checks again.


Build sequencing: the next integration candidate uses build 25, after the Beta 14.1 support-link patch (build 24). Earlier validation in this document refers to the previous candidate artifact.
