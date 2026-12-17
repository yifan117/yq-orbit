# Orbit 0.2.2 Beta 8 · Build 16

14 December 2026 · Apple silicon · private beta

**Decision** — Continue private testing and free registration. Keep checkout and public downloads closed.

## Mac app

- 71 tests passed across 10 Swift suites. These include 7,680 simulated panel configurations, 322,102 drawer input sequences, all 256 assignments of eight menu items and rapid tab changes with motion enabled and reduced.
- 78 layouts rendered. Size checks passed for the notch, expanded tabs and tools. Visual review covered all 25 tools, a full Shelf, long track titles, custom timers, both display settings, small panels and the permission editor. Short editors scroll to reveal the remaining controls.
- Across 50 warm tab layout and display requests the median was 10.2 ms and the 95th percentile was 20.0 ms. This is local layout timing during a build. It does not measure full input latency or guarantee a frame rate.
- Interactive debug checks passed on the 1512 × 982 display. These exercised the five tabs, tool pages and symbols, detached panels, search, drawer hover and click sequences, interrupted animations, system sleep assertions and the simulated sleep handler. macOS hid the debug menu slot, so this run exercised the notch fallback. A visible menu slot and real icon moves still need independent verification.
- Customer and private builds compiled. Binary checks found no known screenshot fixtures, audit entry points or sample account strings. Both were ad hoc signed. The private ZIP passed extraction, signature, byte comparison and checksum checks. Customer packaging refused the private channel. After the local update, macOS confirmed both Awake assertions.
- Regression tests cover token import errors, alias fields, repeated message updates, missing readings, interface changes, counter resets and clearing a stopped spectrum.

## Tool data

The review traced the source of each result. Labels, timer presets, supported formats and system identifiers are fixed configuration. Demo content belongs to test inputs and marketing captures.

| Tools | Source |
| --- | --- |
| Launcher, Clipboard, Quick notes, Snippets, Prompter | User selections, opt-in pasteboard history, Vision and local preferences |
| Capture, Eyedropper, Convert & zip | macOS selection tools, image and video frameworks, local files and Archive Utility |
| Shortcuts, Calendar, Reminders | Apple Shortcuts and EventKit after the user requests access |
| Stopwatch | Elapsed time and saved Focus completions |
| Audio & mic, System stats, Devices | Core Audio, host statistics, network counters, IOKit and mounted volumes |
| Tile windows, Keyboard, Alerts, Appearance | Window accessibility, keyboard events, system state, local preferences and selected animation files |
| Mirror, Lyrics, Visualizer, Terminal | Camera session, selected LRC file and player, system audio samples and a local zsh process |
| AI usage | User-imported JSON, JSONL or simple CSV. Provider names identify import slots. No live quota or billing connection. |
| Suggestions | YQ account service and verified email. Beta feedback access is separate from a customer licence. |

## Web and accounts

- All 44 website tests passed at [730cf8a](https://github.com/yifan117/orbit-website/commit/730cf8a). npm audit found no reported issues in production dependencies.
- Checked the live Orbit, YQ and account pages at 320, 375, 768, 1024 and 1440 pixels in Chrome. Checked all five previews, four clips, the full demo, feature filtering, registration and privacy dialogs, and both suggestion links.
- A local session used simulated email, billing and storage with the real hub handler. A free account signed in, submitted one idea, saw its status after reload and signed out. No live message or payment was sent.
- Production reported registration and accounts enabled. Checkout and download returned 503, the unauthenticated session returned 401 and an unsigned webhook returned 400.
- Stripe reported live charges enabled and active card payments. The dashboard displayed a separate payout notice. This review did not create a live charge.

## Outstanding before paid release

1. Sign the customer build with Developer ID, notarise, staple, verify the download on a clean second Mac and replace the blocked archive and digest.
2. Test the full purchase, email, licence, download, sign-out and refund flow with controlled accounts. Confirm real suggestion delivery and replies.
3. Verify permissions and real devices on supported macOS versions. This pass did not grant access, move live menu icons, change audio routing, run a user shortcut, modify reminders, capture private audio or video, or place a call.
