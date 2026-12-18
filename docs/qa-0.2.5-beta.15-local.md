# Orbit Beta 15 local acceptance

17 December 2026 · macOS 27.2.1 · Apple silicon · 0.2.5, build 25

Installed in `/Applications/Orbit.app`. Includes the optional signed Orbit Utilities companion. Both signatures use the existing Apple Developer team and strict verification passes after installation. This is a **local development beta**, not a public release. New notarisation is blocked: `notarytool` reports that the Keychain profile `Orbit` has no password item. Gatekeeper approval was not claimed and no security protection or quarantine setting was changed.

## Fixes found during this pass

- Tab slide direction follows the customised visible order.
- One-shot actions do not offer a misleading Detach command.
- Audio & mic opens the same Audio destination as a pinned Audio action.
- The quick action editor now has a visible Done button, Escape dismissal and standard File → Close Window / Command-W support. Quit Orbit / Command-Q works from the editor through the application menu.
- A direct audio-companion launch suppresses the unrelated feature chooser.
- Device pickers retain an explicit unavailable state during device transitions.

## Checks performed

| Area | Result |
| --- | --- |
| Native automated checks | 106 tests passed, including 9,216 geometry combinations |
| Companion harness | 4,087 checks passed: audio URL routing, mixer and device priority |
| Installed code | Strict nested signature verification passes |
| Bar editor | Open, search, pin, unpin, five-item limit and arrow reorder tested manually |
| Bar recovery | Removed all pins, closed the editor with Done, reopened it through More, restored defaults |
| Tool shortcuts | Pinned System stats, opened its live reading, confirmed a single selected item; replaced the temporary pin afterward |
| Persistence | Custom bar survived real quit/relaunch; final order is Music, Shelf, Awake, Audio, Tools |
| Window controls | Done and Command-W close the editor. Command-Q exits the actual Orbit process from the editor, confirmed before relaunch |
| Native audio | Real output, microphone and sound-effects devices listed; hardware levels read successfully |
| Setup recall | Saved a temporary setup, changed output level from 0.3750000298 to 0.3500000238, recalled the setup and verified exact original level restored |
| Setup removal | Temporary setup removed; saved preferences independently checked for its absence |
| Mute | Speaker mute/unmute tested; original unmuted state restored |
| Companion entry | Open per-app mixer opens Orbit Audio directly; its explicit Enable action exposes the live mixer |
| Per-app controls | Real running apps enumerated. Spotify changed to 95%, reset to 100%, and the visible reset result checked |
| Awake | Both idle system and display sleep assertions verified in `pmset`; allowing display sleep removes only the display assertion; Stop removes both |
| Settings cleanup | Original master/microphone levels, output route, mute state and Awake off state restored. Audio remains pinned for the user |
| Visual review | Native Audio, editor, empty bar, restored bar and mixer reviewed on the actual screen |
| Native idle sample | Collapsed Orbit used 0.0% average CPU over a five-second CPU-time sample; resident memory 81.9 MiB. Companion was closed during this measurement |

## Limits

The idle sample is not an audio-load benchmark or proof of zero lag. Native drag reordering was not conclusively automated; arrow reordering was verified. No physical sleep/restart, external audio device disconnect, AirPlay receiver, multi-output hardware, clean-machine permission approval or measured playback/latency test was performed. Spotify per-app control UI was verified; its audible gain was not measured. Existing Automation access was already unavailable in the old app, and no new macOS privacy approval was granted during this pass.

EQ, Audio Unit hosting, headphone profiles, output groups and the other remaining audio parity items are still under development. See [the capability inventory](orbit-audio-parity.md).

The previous app and preferences are retained privately under `~/Library/Application Support/Orbit/Backups/before-beta15-build25-20261217/`. The public website, release assets, Homebrew cask and signed update feed were not changed.
