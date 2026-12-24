# Orbit desktop tools

Open **Tools** beside Awake or press **Control–Option–K**. Search by name or purpose, such as *OCR*, *RAM* or *GIF*. Return opens the first match. An exact snippet shortcut takes priority. Escape dismisses the palette.

**Suggestions** opens the account and feedback form. Search for *login*, *feedback* or *idea*. Sign in with a free Orbit account. No purchase is required. Enter up to 2,000 characters and choose **Send suggestion**. Your account email accompanies the message so you can receive a reply. The draft stays in memory while switching tabs. Sign-out clears it.

Right-click a tab to detach it, or use the window button inside a tool. Drag the detached panel by its background. One detached panel is available at a time. Detaching a second tab replaces the first. Search and navigation inside a detached Tools grid stay separate from the notch.

## Write and organise

| Tool | How it works |
| --- | --- |
| Launcher | Pin local apps and click to launch. Right-click to unpin. Launcher pins stay inside Orbit. The menu bar editor controls Bar and Overflow separately. |
| Clipboard | Enable **Remember new copies** to collect up to 40 recent items in memory. Search text, file names and words recognised by Apple Vision. Click a result to copy it or choose **Copy text** on an image. Very large entries are skipped. Turning history off, quitting or suspending clears it. Concealed and transient pasteboard types are skipped. Apps can put secrets on the clipboard without those markers. |
| Quick notes and Prompter | Edit one local note. Open Prompter to play, pause, rewind or adjust scrolling speed. Detach the reader to keep it visible. Delete the note text to clear it. |
| Snippets | Add a shortcut and its expansion. Search for the shortcut and press Return to copy, then paste with Command–V. Delete unused entries in Snippets. Notes and snippets are plain text. |
| Calendar and Reminders | Connect each separately. Calendar shows upcoming events for seven days. Reminders lists up to 100 incomplete items and saves new items to the default list, optionally with a due date. Review the destination account in Reminders if you use sync. |
| Stopwatch | Tracks elapsed time for this launch. Focus completions contribute to the daily count and streak. The chart shows seven days and retains up to 1,000 completion times locally. |

## Files and workflows

- **Capture** saves a selected region in Pictures and copies it to Shelf and the clipboard. Screen capture may require system permission. Delete the image in Finder to remove the file. **Eyedropper** copies an sRGB hex colour.
- **AirDrop** and **Copy path** are available from the ellipsis beside each Shelf item. Choose a recipient in the system picker or cancel to keep the file local.
- **Convert & zip** adds files to Shelf. Use the ellipsis on a row to select an action. Choose a fresh destination. Orbit creates ZIPs and hands extraction to Archive Utility. Image export supports HEIC, JPEG, PNG, TIFF and PDF, up to 8,192 pixels on the long edge. GIF export takes up to ten seconds from the start of a video at ten frames per second and up to 640 pixels. Originals stay in place.
- **Shortcuts** loads names from Apple Shortcuts on request. Selecting a name runs the shortcut immediately with its configured actions and permissions. Run only shortcuts you trust.
- **Terminal** starts a real local zsh session with your account privileges. Detach first if you need to switch tabs. Leaving the tool terminates its shell. Commands can still create independent processes or change files.

## AI usage

Open **Tools → All tools → AI usage** or search for ChatGPT. Each source is optional. Orbit keeps results in memory and shows them separately to avoid counting the same activity twice.

**Overview** shows the remaining percentage and local reset date and time for each window that Codex and Claude Code report. Check each provider independently. Both refresh while Overview is open. Click a provider name for details. If a reset passes before a fresh reading arrives, the bar shows “Awaiting update”. Missing windows do not imply unlimited usage.

### Estimated API value

Overview defaults to **AUD**. Use the currency menu to change all displayed estimates. Orbit remembers the selected currency. The exchange-rate table starts with [Reserve Bank of Australia rates](https://www.rba.gov.au/statistics/frequency/exchange-rates.html) from 18 December 2026 (A$1 = US$0.6466). Choose **Rates & assumptions → Refresh rates** to fetch the latest [RBA feed](https://www.rba.gov.au/rss/rss-cb-exchange-rates.xml). Orbit sends no token data and keeps the last valid table if the update fails. All periods use the same dated exchange rate. API price lists remain in USD.

**Today**, **This week** and **This month** overlap. The week starts Monday and the month starts on the first. With local history enabled, Orbit uses this Mac’s time zone, changes in cumulative Codex counters and timestamped Claude Code messages across local accounts. It reads existing session files on the first pass, then checks for changes every 15 seconds while Overview is open. Missing or deleted logs and work on other devices may reduce coverage. **Show Codex report** switches to the account’s supplied date labels and daily totals. The report can lag. A missing day appears as “Not reported” when no figures are available for the period. Orbit keeps these sources separate to avoid counting the same work twice.

With local history enabled, select **Combined**, **ChatGPT** or **Claude** to filter the period cards and **Daily usage** chart. Combined stacks ChatGPT (Codex) tokens in mint and Claude Code tokens in lavender. The orange line shows estimated API value for the selection. Orbit prices each provider separately before adding the amounts. The two figures below the combined chart show the selected day’s split. A missing provider contributes no estimate and appears as unavailable. The Codex account report only covers ChatGPT. The lifetime summary always includes all available sources.

**Daily usage** plots tokens and estimated API value on the same dates. Each scale starts at zero and adjusts to the visible range. Hover over either chart for that day’s figures. Click to pin a date and click again to release it. Choose 7, 14, 30 or 90 days and use the arrows for earlier or later dates. Gaps indicate missing records. A reported zero has a marker at the baseline. Changing the currency, reference model or data source also updates the chart.

The dollar figures estimate equivalent API value at reference rates. Your subscription price, actual models, long contexts, tools, discounts and invoice can differ. Open **Rates & assumptions** to switch models or see the underlying mix. Standard prices checked on 18 December 2026 are in USD per million tokens.

| Reference model | Fresh input | Cache read | Output | Cache write |
| --- | ---: | ---: | ---: | ---: |
| [GPT-6.3 Astra](https://developers.openai.com/api/docs/pricing/) | $8 | $0.40 | $40 | Included as fresh input |
| [GPT-6.2 Sol](https://developers.openai.com/api/docs/pricing/) | $2 | $0.10 | $10 | Included as fresh input |
| [Claude Sonnet 5.5](https://platform.claude.com/docs/en/about-claude/pricing) | $2 | $0.10 | $10 | $2.50 |
| [Claude Opus 5.5](https://platform.claude.com/docs/en/about-claude/pricing) | $4 | $0.20 | $20 | $5 |

- **Codex** supplies a lifetime count without a lifetime breakdown. Select **Use local history for live periods & Claude Code** to compare **Assumed** and **Local mix** on Overview. Both prices are per million tokens. Assumed uses 9% fresh input, 90% cached input and 1% output. Local mix uses the proportions recorded across Codex accounts on this Mac for account totals and each period’s own breakdown for local dates. Cached input costs less, so the same token count can have a different estimated value. Reasoning is included in output.
- Switching the mix keeps token counts, history, Claude estimates and plan limits intact. **Show Codex report** changes the source of the counts separately. Orbit remembers the mix preference, but uses the assumed mix until local Codex counts are available. Local history is off by default. Orbit remembers your choice when you reopen the notch or restart Orbit. To turn it off, open **Rates & assumptions** and choose **Clear local estimates and stop reading logs**. This clears the in-memory estimates and leaves your original logs and pricing preference intact.
- **Claude** supplies percentages without a lifetime token count. Local estimation reads Claude Code project logs, including subagents, and uses the fullest counters for each assistant message ID once. Cache writes use the five-minute rate. Missing or deleted logs, web-only activity and manual imports are excluded. A partial estimate identifies unavailable coverage.
- The optional scan runs locally while Overview is open, rechecking changes every 15 seconds. It can cover different accounts and periods for each provider. Open **Rates & assumptions** to clear the sample and stop scanning.

### Provider details

- **ChatGPT** uses the local [Codex app server](https://developers.openai.com/codex/app-server/). Choose **Connect ChatGPT via Codex** to check the active Codex account. If signed out, choose **Sign in with ChatGPT** to continue in your browser. Codex handles credentials and contacts OpenAI. If Codex is using another provider, switch accounts in Codex first. **Disconnect** clears the Orbit report and leaves Codex signed in.
- The account tab checks approximately once a minute while open. Refresh manually with the circular arrow. On a temporary failure Orbit labels the previous check, retries after five seconds and then checks once a minute. A confirmed sign-out clears the report. Usage windows, reset times and credits depend on the account. Some plans [share limits with ChatGPT](https://help.openai.com/en/articles/20001625-understanding-chatgpt-and-codex-shared-usage-limits). Token counts cannot predict remaining messages. Newer versions may also report lifetime tokens, peak daily usage and streaks. The chart shows up to 14 reported days. Click **Daily tokens** for all available dates. History can lag behind current usage.
- **Claude → Check Claude usage** asks the local Claude Code CLI for five-hour, weekly and model-specific limits when available. If signed out, select **Sign in with Claude Code** to start [Claude Code’s own browser sign-in](https://code.claude.com/docs/en/cli-reference). Claude Code manages credentials. Personal plan limits require [Pro, Max or Ultra](https://support.claude.com/en/articles/11145838-use-claude-code-with-your-pro-max-or-ultra-plan). Orbit shows an eligibility notice for Free or signed-out accounts. You can cancel browser sign-in from either view. Sign-in times out after 45 seconds and usage checks have a 15-second timeout. A timeout alone does not establish your plan. Orbit sends no model prompts and requests no tools. The tab refreshes a successful report once a minute while open. Disconnecting clears the view and leaves the CLI signed in. If the installed CLI lacks the control request or the plan has no usage report, use [Claude’s usage page](https://claude.ai/settings/usage).
- **This Mac → Claude Code** watches the latest recorded assistant response in each of up to eight recent local sessions. Each row shows the model, new input, output, cache creation and cache reads. The total is for that response. Logs live in `~/.claude/projects`. Orbit checks the last MiB of each selected session file for complete rows every five seconds while the watch is active. No prompt or response text is retained. Web-only chats do not create these local logs.
- **This Mac → Codex → Watch local sessions** reads local Codex logs every five seconds while open, across accounts. Expand a session for cumulative and last-response counts. Cached input is included in input, and reasoning is included in output. Session totals can span multiple days. **Stop** clears the list. Logs can contain conversation text. Orbit only retains the folder name, session identifier, timestamp and token counts, and sends none of them anywhere.
- **Import** summarises one selected file per provider. Import again to refresh. A failed import clears that provider’s last count. Supported inputs include Codex cumulative token records, Claude Code message usage, JSON rows with total_tokens or totalTokens, and simple unquoted CSV exports with a Total Tokens column. Files are limited to 16 MB. Totals describe the chosen data and may differ from a provider's bill or quota.

Orbit looks for the CLI bundled in ChatGPT or Codex under `/Applications` or `~/Applications`, then in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`. The optional `account/usage/read` method depends on the installed CLI and account. Account limits can still work when history is unavailable. The local Codex view checks the eight most recently modified rollout files in the Codex sessions directory under `CODEX_HOME` (default `~/.codex`). It reads up to 64 KiB of header and the last MiB per file. Files with no complete, readable token event in that range are skipped. Missing data is never treated as zero.

The Claude tab looks for `claude` under `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin` and `/usr/local/bin`. The standalone test app can also use its own local install of the Anthropic CLI. The optional `get_usage` control request can change between CLI versions. The request format follows the [Orbit Utilities reader](../Utilities/Sources/YQUtilities/Services/AgentUsage/AgentClaudeServer.swift). See [upstream authorship and GPL-3.0-or-later notices](../Utilities/UPSTREAM.md).

## Media and devices

- **Lyrics** follows the connected Music or Spotify player using a timed LRC file you choose. Load another file when the track changes. **Visualizer** uses a local FFT of system audio through ScreenCaptureKit. It requests system capture access and registers only an audio output. **Mirror** uses the camera while its preview is open. Neither tool saves recordings.
- **Audio & mic** selects the default output and requests hardware mute on available inputs. Some devices reject mute. Check the result in your meeting app. A newly connected input needs its own mute action. Unmute individual inputs in the same tool.
- **System stats** shows a dash until a reading is available. It samples CPU, active, wired and compressed memory, and physical network interfaces once per second while open. Values can differ from Activity Monitor.
- **Devices** lists batteries reported by macOS and local external volumes. Use **Manage Bluetooth** for pairing. Accessory percentages and AirPods detection depend on the device and audio route. Eject acts on the volume's device and may unmount other partitions.

## Appearance and automation

- **Tile windows** needs Accessibility. Focus a window, then choose Left, Fill or Right. Optional drag tiling checks whether the focused window moved when you release at the notch. Some apps constrain size or placement.
- **Keyboard** can recognise two Control taps and display Caps Lock and modifier changes. Typed characters are excluded. Cleaning mode suppresses ordinary typing while Orbit has focus for up to 30 seconds. Command–Escape exits. System shortcuts can still work.
- **Appearance** adjusts the expanded size. Tools uses at least 540 × 376 points. A black strip can blend the cutout into the menu bar. Choose a trusted vector Lottie JSON under 512 KB without external assets for the idle icon. Reduce Motion disables playback.
- **Alerts** controls optional system key feedback, camera activity warnings, output changes, battery thresholds, drive ejection, downloads and screenshot staging. Folder checks are limited to Downloads and Desktop. A stable new file is treated as finished after a short delay. Paused transfers can be misidentified. Screenshot detection uses English file name prefixes. Camera alerts are advisory and can miss short sessions. Brightness feedback indicates direction. The system's own HUD may also appear.
- **FaceTime** actions require Accessibility and one identifiable Answer or Accept and Decline pair in a FaceTime window. Orbit rechecks that pair when pressed. If a call appears solely in Notification Center, respond there. Focus suppression depends on macOS sharing Focus status. Haptics require compatible hardware.
- **Local alerts** are opt-in. Post a distributed notification named `com.yifan117.Orbit.notice` with a plain string object up to 64 characters. The display labels local senders collectively as **Local**. Any process in the session can send a message. Messages cannot run commands or supply click actions and are limited to one every three seconds.

## Preview scope

The desktop interface is in English. Mac Lock Screen widgets and full keyboard interception are outside this build. Protected operations require separate permissions. Review access under **System Settings → Privacy & Security**. Return managed menu icons to Bar before removing Orbit.

SwiftTerm and Lottie are pinned in the package manifest. The app includes their licences and notices for embedded components under Contents/Resources.
