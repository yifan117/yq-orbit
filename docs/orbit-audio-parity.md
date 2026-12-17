# Orbit Audio and custom quick actions

Beta 16 · Feature coverage and remaining validation

## Quick actions

The existing Music, Shelf, Focus, Awake and Tools bar remains the default. More always stays available, including with zero pins. Customize it from More, the Orbit menu, or a pinned item's context menu. Pin up to five tabs or individual tools, unpin them, and reorder them by dragging in the editor or using its arrow buttons. Choices survive relaunch. Removing an action does not disable its feature. All tabs remain reachable from More and all tools from Tools. A separate editor window survives hover dismissal of the notch.


## Implemented in this branch

- An Audio destination, accessible from More and pinnable like any tab; Audio & mic also opens it.
- Native default output, microphone and system sound-effects device selection.
- Hardware volume and mute where the device exposes writable controls. Unsupported controls are described rather than simulated.
- Output stereo balance where supported, and sample-rate display.
- Local named device setups with output/input levels and balance. Setup recall checks that all saved devices are connected first, and does not redirect a missing headset to speakers.
- Device and control listeners active while a native Audio view is visible. No polling timer, audio capture, uploaded audio, or permission request for device settings.
- An explicit entry point to an optional bundled per-app mixer window. Opening this window does not enable the mixer or grant audio permissions. A separate Enable action starts only that feature. Existing feature runtime owns its shutdown and tap cleanup.
- Companion requests explicitly target the bundled app and accept only `yqutilities://audio` with no parameters, credentials, alternate path, port or fragment.

## SoundSource feature coverage

Reviewed 17 December 2026 against the [current official manual](https://rogueamoeba.com/support/manuals/soundsource/). Existing companion implementation and newly compiled UI are distinguished from real hardware acceptance. No proprietary binary, artwork or effect implementation was copied.

| Capability | Current state | Remaining work before parity |
| --- | --- | --- |
| Output, input and sound-effects selection | Native UI implemented | Hardware acceptance across USB, HDMI and Bluetooth |
| Device volume, mute and balance | Native hardware controls; fixed-volume software fallback implemented in system worker | Live fixed-volume HDMI/DisplayPort acceptance |
| Sample-rate selection | Supported-rate picker and real HAL setter implemented | External-device renegotiation and device-loss acceptance |
| Per-app volume, mute and output routing | Existing engine now processes per-source DSP and units | Live consent, measured playback and protected-audio acceptance |
| Boost with peak limiting | Adaptive quiet-passage boost, independent 1–4× overdrive and linked peak limiting | Listening and external-device headroom acceptance |
| AirPlay routing | Existing manager plus post-DSP group fanout implemented | Real receiver, reconnect, authentication and latency acceptance |
| Device priorities and output hotkeys | Workspace exposes optional existing features; source hotkeys added | Live fixed-output media-key and Accessibility acceptance |
| Per-app ordering, favourites and menu pins | Existing ordering plus independent per-source status items | Manual pin and source-exit acceptance |
| Named configurations | Devices, source levels/routes, arrangement and complete effects snapshots; import/export/rename/remove | Full live route/effect recall after audio consent |
| 10-band and system-wide EQ | Measured ten-band DSP, preamp, smoothing, factory/custom presets, bypass; separate post-mix worker | System capture requires macOS approval on this Mac; live worker acceptance pending |
| Automatic loudness boost | Independently implemented envelope-based quiet-passage levelling, bounded to 4× | This is not a replica of a proprietary algorithm; listening acceptance pending |
| Headphone correction | Search/download official AutoEq library; strict parametric imports (peak, shelves, high/low pass), saved-profile management and profile processing | Physical-headphone listening acceptance |
| Per-app balance and pan | Stereo DSP, including channel-preserving pan and automation hooks | Measured live per-app capture acceptance |
| Audio Unit effects | Apple/AUv3 host and separate AUv2 helper, discovery/favourites, ordered chain, custom/generic controls, factory and file presets, bypass and failure fallback | Third-party component/hardware matrix; global custom-interface round-trip acceptance after audio consent |
| Output groups | Public group devices; private per-app fanout, member gain/mute, drift compensation, lifecycle/fallback and shared default-output bus | Physical multi-output and AirPlay receiver acceptance; connected physical clock required |
| System/app meters and menu-bar controls | Explicit meters, passive microphone policy, independent source pins | Live capture consent and source-exit acceptance |
| Mute timers | Owned mute leases; external unmute/device change cancels; shutdown restores owned levels | Manual live timer and device-loss acceptance |
| Input signal meters | Off/passive/active modes; passive checks other input clients, active follows workspace/input-pin visibility; explicit microphone approval | Live consent, passive stop/start, revocation and Bluetooth-call acceptance |
| Independent sound-effects output levels | Real hardware volume/mute for a separate alerts device, listeners and configuration persistence; shared-device levels are explicitly linked | Physical second-device acceptance |
| Unified effects ordering | Built-in EQ, headphone correction, boost/stereo and individual Audio Units share a saved processing order; final limiter remains last | Live route rebuild acceptance |
| Quick Configs menu-bar menu | Optional saved-configuration status menu with empty state, recall and workspace link; toggle and workspace recall tested | Actual status-menu selection and shortcut registration acceptance |
| Apple Shortcuts automation | 24 App Intents and packaging extraction hook implemented | Full Xcode metadata processor is absent; actions are not registered in this local build |

The full parity target includes the official manual's [system controls](https://rogueamoeba.com/support/manuals/soundsource/?page=system-devices), [app controls](https://rogueamoeba.com/support/manuals/soundsource/?page=application-adjustments), [configurations](https://rogueamoeba.com/support/manuals/soundsource/?page=quick-configs), [built-in effects](https://rogueamoeba.com/support/manuals/soundsource/?page=built-in-effects), [Audio Units](https://rogueamoeba.com/support/manuals/soundsource/?page=audio-unit-effects), [AirPlay](https://rogueamoeba.com/support/manuals/soundsource/?page=airplay), [groups](https://rogueamoeba.com/support/manuals/soundsource/?page=output-groups) and [Shortcuts](https://rogueamoeba.com/support/manuals/soundsource/?page=shortcuts).

## Verification and release boundary

- Native app: 106 Swift tests, including new persistence, sanitization, selection, capacity and preset-validation cases, and 9,216 display/window combinations.
- Companion: signed release build succeeds. Focused harness run passes 4,093 checks across `orbit-audio`, `mixer` and `audio-priority` (including 18 URL routing checks).
- Native UI audit: 113 rendered layouts including Audio, custom pins, no pins and constrained screens. Warm layout/display-request timings are recorded separately; these are not measurements of audio latency or frame delivery.
- Interactive mock: manually tested removal, addition, selection, reordering and all three variants in the in-app browser.
- Installed and tested locally on 17 December; see [local acceptance report](qa-0.2.5-beta.15-local.md). This remains unreleased, Developer ID signed, and not newly notarised because the saved notary credential profile is absent. No security protections or new privacy approvals were changed.
- Per-app control UI was exercised locally; measured playback, AirPlay, multiple outputs, wake/reconnect, denial/revocation, protected audio, third-party plug-ins and competing audio tools still require acceptance tests before release. Keep the current public app until those checks and the remaining acceptance gaps are complete. See [Beta 16 local report](qa-0.2.6-beta.16-local.md).
