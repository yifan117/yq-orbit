# Orbit Beta 16 local audio acceptance

17–18 December 2026 · Apple silicon · macOS 27.2.1 · 0.2.6 build 26

This is a local Developer ID signed candidate, not a public release or a claim of complete SoundSource parity. The capability inventory records the remaining gaps.

## Verified

- 106 native Orbit tests passed. Existing mixer, audio routing and priority harness: 4,093 checks passed. Continuity fixtures deliberately configure neutral effects; new DSP and group behavior is tested separately against its production files.
- Production DSP and tap-buffer safety: 114 checks passed, including measured 6 dB sine-wave gain, all ten center-frequency responses at three sample rates, bypass, pan, quiet-signal boost, silence and invalid-profile rejection.
- Headphone library: 14 checks passed for saved profiles, replacement, rename, active labels, relaunch/removal, catalog provenance and fixed upstream URL bounds.
- Production group renderer and control models: 43 checks passed, including planar/interleaved layouts, independent destination levels, mono folding, silent tails, invalid-layout rejection, configuration validation and mute ownership.
- Software media-key routing: 16 checks passed for native pass-through, press/release ownership, repeat suppression, fine steps and output-change safety.
- Real Apple Audio Unit tests passed: 23 installed effects discovered, measured lowpass attenuation, exact bypass, bounds and preset identity/size checks.
- Signed isolated helper passed real PCM processing, parameter changes, preset export and bypass. Killing its fixture process verified finite dry fallback and a nonblocking callback.
- Direct read-only HAL smoke test resolved the actual speaker UID and rejected an absent UID. Device picker showed output 48 kHz and input 44.1 kHz.
- Manual workspace navigation, EQ controls, configuration save/apply, supported-rate readings and upstream AutoEq search were exercised. The corrected Audio → Tools → Audio handoff was verified on the installed app. Temporary QA configurations were removed. No measured gain claim is based on slider appearance.
- The synthetic optimized ten-band stereo/boost workload rendered 10.67 seconds in about 0.16–0.43 seconds across the focused runs (roughly 1.5–4% of the real-time budget). This excludes HAL, plug-ins, network routes and UI, and is not a whole-app latency or zero-lag guarantee.

## Fixes during acceptance

- Isolated host readiness now waits for render/UI resources; the earlier handshake let startup audio pass through dry for about 200 ms.
- Late isolated effects crossfade to a delayed dry block rather than waiting in the audio callback.
- Captured input layouts are checked before reading a tap. Missing/reordered tap buffers never fall back to a duplex device’s microphone. A changed layout stops the worker and restores original playback.
- Device UID translation uses Core Audio's qualifier argument, fixing system processing and group device lookup.
- The global worker initializes its accessory application context, excludes only its own render process and has a bounded parent startup watchdog. It does not capture the parent mix into itself repeatedly.
- Audio and Tools launches have separate strict URL routes. Reopening the companion preserves the requested workspace instead of covering it with generic settings.
- Disabled EQ also disables its preamp control. Icon-only management menus were omitted by macOS accessibility; labelled text menus now expose their actions. The installed configuration menu was opened and its Remove action successfully deleted the temporary fixture.
- The sound-effects percentage now rounds consistently with the native mixer, and the section picker no longer wastes a column on a wrapped label.
- Software-volume reads use the mixer’s cached device snapshot, avoiding synchronous HAL queries from UI reads and media-key handling. Unmeasured latency telemetry was removed.
- The previously running translocated `Orbit 2.app` copy was stopped so it cannot overlap the installed candidate.

## Latest integration

The remaining four feature implementations are now present: off/passive/active microphone metering, independent sound-effects device levels, an optional saved-configuration status menu, and combined built-in/Audio Unit ordering. Microphone capture policy passes all 48 Boolean/mode combinations. The production render pipeline was exercised with a real Apple lowpass before and after adaptive boost; measured output changed with the order. These implementations still require live acceptance where listed below.

Effects-store checks cover 13 cases for transient pin-meter leases, persistence, bounds and atomic configuration restore. Worker entry points reject an unrelated parent before capturing audio, while a matching signed test runner can use the sandboxed Audio Unit child. Native Orbit verifies the companion signature on a background task, with the latest launch request taking precedence.

## Final local install and review

- Installed and launched `/Applications/Orbit.app`, 0.2.6 Beta 16 build 26, with strict nested signature verification. The installed companion executable hash matches the final build. No release tag, public asset, website/feed or Homebrew change was made.
- Verified native speaker level 0.3750000298 and microphone level 0.6156862974; Spotify remains at 95%. Sound-effects volume was changed to 30% through the UI, confirmed from HAL feedback, and restored to its original value. Saved-configuration recall, effect reordering/reset, all four workspace destinations, neutral default mic state and labelled configuration management were exercised. The temporary configuration was removed through the corrected UI, and the optional configuration menu was restored off.
- A 10.02-second idle sample recorded no CPU-time increment at the 0.01-second counter resolution for Orbit or the companion (under 0.1% of one core at that resolution). Resident memory was 35.2 MiB and 86.0 MiB respectively. Capture, meters and plug-ins were inactive; this is not a live audio latency/load benchmark.
- Final validation: 106 native tests; 4,093 companion routing/priority regression checks; 248 focused DSP/model/policy checks; two worker-parent rejection checks; and real direct/isolated Audio Unit processing, mixed ordering and crash fallback scenarios passed. The native audit rendered 113 layout fixtures; it is not a claim that every image received a visual comparison.
- The security diff skill completed scan `c5e347b7-1216-4e1b-aafb-b69cd88fb3d4` for `ce669de..4587302`, reviewing 61 changed files with zero reportable findings and two deferred live acceptance areas. This is an implementing-agent review, not an independent audit or a zero-vulnerability guarantee. The later six-file UI/latency follow-up was reviewed directly: it changes labels/rounding, removes unused telemetry and replaces main-thread HAL reads with existing cached route guards; it does not expand permissions. The sealed report remains bound to its original commit.
- Security scan token accounting was marked partial/turn-in-progress by the host, so its totals are not final.

## Pending acceptance and release gates

1. macOS capture authorization blocks the final live system-output test. A control-thread sample showed Core Audio waiting during IO-proc registration; TCC logs identified an outstanding authorization prompt. No new access was granted automatically. Original audio is restored when the worker exits or its watchdog stops it.
2. Microphone metering requires a separate explicit Microphone approval. Live input levels, passive last-client teardown, visibility, sleep/wake and permission revocation remain unverified; model policy checks do not establish hardware behavior.
3. Full Xcode is absent. The 24 App Intents compile, but `appintentsmetadataprocessor` is unavailable in standalone command-line tools, so Shortcuts registration and manual invocation are unverified.
4. No third-party Audio Unit, external USB/HDMI device or AirPlay receiver was available for a full matrix. Multi-output physical synchronization, hot unplug, sleep/wake and third-party custom interfaces are unverified. Direct AirPlay-only routing uses the existing manager; groups require a physical clock.
5. Custom-interface changes now capture parameter events/window closure (or the isolated host’s bounded state poll), relay global worker state and persist without rebuilding/detaching the active interface. Production-state persistence checks are included; third-party and global window behavior still require manual acceptance after consent.
6. Fixed-output software volume now has an opt-in physical media-key path, separately from monitor/DDC handling. It caches only the output UID on the keyboard thread and queues gain changes on main. Ownership/repeat/modifier/device-change behavior has 16 pure event checks; live HDMI/DisplayPort and Accessibility authorization remain hardware acceptance gates.
7. The saved notary profile was rechecked during this pass and is absent. This candidate is signed locally and has not received fresh notarisation/stapling. No Gatekeeper or quarantine protection was disabled.

Run `ORBIT_TEST_SIGN_IDENTITY='matching Developer ID' bash Utilities/Tools/test-orbit-audio.sh '/absolute/path/to/Orbit Utilities.app'` for focused production-file checks. Model tests use explicit boundary doubles and do not mutate real hardware.
