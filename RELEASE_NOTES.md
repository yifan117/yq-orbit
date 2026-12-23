# Orbit 0.2.13 Beta 23.1

Build 47 · Apple silicon · macOS 14 or later

### A responsive notch

Opening Orbit Utilities after an update could leave the notch unresponsive. If Utilities needs to restart, you can now choose Later or Restart Utilities directly in Tools or Audio. Choose Later to finish a recording or save your work first.

### File pickers and updates

You can close and reopen the notch while an Open or Save window is on screen. The window stays connected to the task you started.

If an update window needs your attention, clicking the notch brings it back to the front. If Orbit is already checking for updates, a notice appears in the notch.

# Orbit 0.2.13 Beta 23

Build 46 · Apple silicon · macOS 14 or later

### Discover in Orbit Utilities

Open Tools and choose Orbit Utilities to explore Discover. Search by task or Mac app name, compare features and choose Enable to add a shortcut to My tools. The six built-in tools are Clipboard, Tile windows, Capture, Menu bar, File shelf and Audio & mic. Each has a link to its source code.

Choose Install to add a standalone app to your Applications folder. [Orbit Storage](https://github.com/yifan117/yq-orbit/tree/b64a0c4ff877343260d576de5a288252ef675d15/Standalone/OrbitStorage) shows which folders take up space. [Orbit Markup](https://github.com/yifan117/yq-orbit/tree/b64a0c4ff877343260d576de5a288252ef675d15/Standalone/OrbitMarkup) lets you annotate an image, redact details and export a copy.

Orbit Utilities now comes first in the default Tools list. A one-time introduction helps you find it. Orbit keeps your customised list and remembers the notch tab you choose when you reopen the app.

### Clipboard and window controls

Clipboard can find text in copied images while more accurate recognition finishes. Clearing history also discards a copy waiting to be added.

Tile windows leaves a window in place if the app refuses to resize it. Large gaps no longer push a tile outside its assigned area. Clock and Control Centre stay locked when Orbit restores your menu bar layout.

### Audio controls

On devices without a master volume control, Orbit hides the slider and skips saved volume changes if any channel level is missing or invalid.

Devices with more than 64 channels no longer show a slider that changes only the first 64. Native master volume controls remain available.

### Finder and downloads

Turning off file creation during the final settings check cancels a queued Finder request. Orbit also recognises renamed downloads when the watched folder path has no trailing slash.

# Orbit 0.2.12 Beta 22

Build 45 · Apple silicon · macOS 14 or later

### Click to open

Click either side of the notch to open Orbit. If you prefer hovering, turn on Open notch on hover in Settings. The menu bar drawer keeps its own hover setting.

### Faster notch and music controls

The notch opens and closes faster. Quickly reopening it during a close no longer leaves an invisible panel blocking clicks. Spotify and Apple Music controls can interrupt a status check, and Orbit discards stale commands after a stall.

### Awake with the lid closed

On a supported MacBook, plug in, start Awake and enable With lid closed for this session. Wait for the support check before closing the lid. Use a hard, well-ventilated surface and keep your Mac out of bags.

Unplugging, high temperatures, stopping Awake or quitting Orbit turns the option off. Only regular Awake resumes on relaunch. macOS can still put your Mac to sleep. If Orbit and its helper both stop unexpectedly, restart your Mac to restore normal lid sleep.

# Orbit 0.2.11 Beta 21

Build 44 · Apple silicon · macOS 14 or later

### Compare Codex estimates

Open AI usage → Overview and enable local history to compare two prices per million tokens in your chosen currency. Assumed uses 90% cached input. Local mix uses the proportions recorded on this Mac. Cached input costs less, so the same number of tokens can have a different estimated value.

### Keep your preferred view

Orbit remembers your choice and updates daily, period and lifetime Codex estimates. Switching leaves your token counts, history source, Claude estimates and plan limits unchanged. These estimates show equivalent API costs and do not represent a bill.

# Orbit 0.2.10 Beta 20.3

Build 43 · Apple silicon · macOS 14 or later

### One Orbit after updating

When two launch requests arrive together, only one copy of Orbit opens. This prevents a second notch panel and duplicate Awake sessions.

### Matching versions in Orbit Utilities

About now shows the correct beta version in Orbit Utilities. If Utilities was open during the update, finish any recordings or edits, then choose Restart Utilities when Orbit prompts you.

### Audio Shortcuts

This build includes all 24 audio actions from Beta 20.2. Existing shortcuts keep their action names and options.

# Orbit 0.2.10 Beta 20.2

Build 42 · Apple silicon · macOS 14 or later

### More reliable audio Shortcuts

Orbit Utilities now waits briefly for your devices to appear when Shortcuts opens it. The device list shows outputs that support the role you chose. Switching microphones now waits for macOS to confirm the change.

### Easier recovery when a device is missing

If a shortcut turns on output groups and then fails or gets cancelled, Orbit turns them back off. You can also unpin an audio app after it quits.

### Clearer configuration names

Save Orbit Audio Configuration now rejects a duplicate name. If you have two existing configurations with the same name, rename one in Orbit Utilities before applying it by name.

### Using the actions

Open Orbit Utilities and enable App volume, then search for Orbit in the Shortcuts action library. The release build checks all 24 actions and their four option lists before signing.

# Orbit 0.2.10 Beta 20.1

Build 41 · Apple silicon · macOS 14 or later

### Revisit the Orbit Utilities tour

Open About in Orbit Utilities and choose Review introduction or Review highlights. Both use the square Orbit icon with the orange notch. The highlights now take you straight to My tools, By task, Quick find or Orbit’s notch settings.

### Finish an update without quitting Orbit

If an older copy of Utilities is still running when you open it from Orbit, you can restart just Utilities. Choose Later if you need to save edits or finish a recording first.

# Orbit 0.2.10 Beta 20

Build 40 · Apple silicon · macOS 14 or later

### A new look for Orbit

Look for the square O with an orange notch in Applications, in the menu bar and beside your MacBook camera. A peach dot still tells you when an update is available.

### One place to customise the notch

Choose Orbit in the Orbit Utilities sidebar to change the appearance, pin and reorder tabs or browse tools. These controls open directly in Orbit.

We’ve retired the separate Utilities notch panel and its 12 extensions. Your old settings stay on this Mac, but layouts won’t transfer automatically. Orbit’s own notch and your pinned tabs stay in place.

### Find your everyday tools

Browse 68 utilities in My tools, By task and Quick find. Menu tabs switch to icons together when space is tight. Snippet search, app updates and keyboard shortcuts are easier to read in narrow windows.

### More room to work

Screenshot tools now sit on the right. The recording editor puts the inspector on the left and playback controls below the timeline. Media conversion keeps output settings beside the action they control.

The mixer lists apps first and identifies each mute button by app name for VoiceOver. Window search has a dedicated header. Process and port lists put search and refresh together, and the feedback form lets you preview optional diagnostics before sending.

# Orbit 0.2.9 Beta 19

Build 39 · Apple silicon · macOS 14 or later

### See when your limits reset

Open Tools → All tools → AI usage to check your remaining ChatGPT and Claude allowances and see when each resets. Select a provider for details, refresh a reading or retry a failed check.

Connect either provider through its own command-line app. Codex handles browser sign-in for ChatGPT and Claude Code handles it for Claude. Availability depends on your plan and installed version. Claude usage requires Pro or higher. You can cancel Claude sign-in at any time. Sign-in times out after 45 seconds and usage checks after 15 seconds.

### Follow a session on this Mac

Open This Mac to watch Codex session totals and recent responses from Codex and Claude Code, including input, output and cache counts. Use Import to review a single file separately.

Turn on local history to refresh the Overview every 15 seconds while it’s open. Claude totals depend on this Mac’s Claude Code logs. Web-only chats are excluded. Orbit keeps the Codex account report separate because it can lag behind and overlap with local activity.

### Compare days and providers

Compare today, this week, this month and all available usage. Weeks start on Monday. Choose Combined, ChatGPT or Claude to filter both the local totals and the chart.

Browse 7, 14, 30 or 90 days at a time. Hover over a day to inspect it or click to pin it. Combined shows each provider’s token count and estimated value alongside the daily total. Gaps mark days with no records.

### Estimate API costs

Choose from 20 currencies, starting with Australian dollars. Open Rates & assumptions to change the reference models or refresh exchange rates from the Reserve Bank of Australia. Estimates show what the same tokens might cost through an API. They don’t measure charges or subscription savings.

# Orbit 0.2.8 Beta 18.4

Build 38 · Apple silicon · macOS 14 or later

### Keep your place in Awake

When Orbit reopens after a quit or an update, an active Awake session resumes with your display setting. Timers keep their original end time. If the timer expired while Orbit was closed, it stays off.

Choose Stop to end the session. Orbit releases its sleep requests when it quits. Putting your Mac to sleep manually ends the session.

### Spotify remembers you

Connect Spotify once. Orbit remembers the connection on this Mac and restores the controls when Spotify is running. It won’t open Spotify or start playback on its own. Disconnect clears the preference.

### Updating from an earlier beta

Earlier versions kept active sessions in memory. After this update, start Awake or connect Spotify once to save your choices for future launches.

# Orbit 0.2.8 Beta 18.3

Build 37 · Apple silicon · macOS 14 or later

### Audio playback

This patch fixes an echo that could occur when Orbit and SoundSource processed the same audio, including when you started playback directly in Spotify.

Orbit now pauses its mixer while SoundSource is running. You can still control playback, select devices and adjust hardware volume.

### Choose which mixer runs

On macOS 14.4 or later, open **App volume → Options** in Orbit Utilities and turn on **Prefer Orbit over SoundSource**. This option is off by default. Orbit asks SoundSource to quit and waits for it to close before processing audio.

If Orbit closed SoundSource, it reopens it when you turn off this option, disable the mixer or quit Orbit Utilities. Check the active mixer's volume and mute settings before resuming playback.

### Update

Choose **Orbit → Check for Updates…**, [download the disk image](https://getorbitmac.com/#install) or run `brew upgrade --cask yifan117/tap/orbit`.

---

# Orbit 0.2.8 Beta 18.2

Build 36 · Apple silicon · macOS 14 or later

### Orbit Utilities

The companion menu, settings and permission prompts now use the name **Orbit Utilities**. Your existing favourites, pinned tabs and settings carry over automatically.

In Orbit, choose **Tools → All tools → Orbit Utilities → Open My tools**. Choose **By task** to browse collections or press **⌘K** to find an individual tool.

### Update

Choose **Orbit → Check for Updates…**, [download the disk image](https://getorbitmac.com/#install) or run `brew upgrade --cask yifan117/tap/orbit`.

---

# Orbit 0.2.8 Beta 18.1

Build 35 · Apple silicon · macOS 14 or later

### More responsive Spotify controls

Orbit keeps responding while Spotify sends track details. Play, pause, seek and volume controls show your changes immediately. Switching players discards late replies from the previous session.

### Custom highlights and update checks

Choose **Settings → Highlight → Custom** to preview a colour, then select **Apply** or **Cancel**. Colour controls stay inside Settings so a floating colour picker can’t cover **Check for Updates…**.

### Update

Choose **Orbit → Check for Updates…**, [download the disk image](https://getorbitmac.com/#install) or run `brew upgrade --cask yifan117/tap/orbit`.

---

# Orbit 0.2.8 Beta 18

Build 34 · Apple silicon · macOS 14 or later

### Menu redesign

Choose your tools, arrange the tabs in your menu and preview the result in Orbit Utilities settings.

---

# Orbit 0.2.7 Beta 17.1

Build 33 · Apple silicon · macOS 14 or later

### Update windows stay visible

Choosing **Check for Updates…** now closes the notch panel before the update window opens. A large panel could hide the result and make Orbit look frozen. The panel stays closed while the alert is open. Dismiss the alert and return to the same tab.

### Read the release log from Orbit

Click the planet beside the notch and choose **Release log…** to see [what changed in each version](https://getorbitmac.com/releases/). The shortcut works even when automatic update checks are off.

### Update from Beta 17

Choose **Orbit → Check for Updates…**. If a window is hidden, press Escape and move the pointer away from the notch. You can also quit Orbit, [download the disk image](https://getorbitmac.com/#install) and replace Orbit in Applications. Homebrew users can run `brew upgrade --cask yifan117/tap/orbit`.

---

# Orbit 0.2.7 Beta 17

Build 31 · Apple silicon · macOS 14 or later

### Make the notch yours

Open the gear beside your tabs to pick a highlight colour, change the panel size or choose an idle animation. Try Peach, Lilac, Mint, Blue, your Mac’s accent or a custom colour. Orbit lightens very dark colours for readability. The update dot stays peach.

### Keep your favourite tools close

Open **Tools → Edit tools** to choose what appears in **My tools**. Removing a tool from this view keeps it available in **All tools** and search. Use the pin beside a tool to put it on the tab bar. If all five slots are full, you can choose which tab it replaces.

Existing pins stay in place. Choose **Edit tabs** to drag them into order. The buttons keep a consistent height as you resize the panel.

### Set a timer in one step

Focus and Break now show presets, a slider and one-minute adjustments together. You can still pause, extend or reset a session without changing your saved duration.

### Share an idea

Click the Orbit logo beside the notch and choose **Suggestions…** from any tab. Opening the form preserves an unfinished suggestion.

### Update

Choose **Orbit → Check for Updates…**, [download the signed disk image](https://getorbitmac.com/#install) or run `brew upgrade --cask yifan117/tap/orbit`.

---

# Orbit 0.2.6 Beta 16.2

Build 30 · Apple silicon · macOS 14 or later

### See when an update is ready

Look for the planet to the left of the notch. A peach dot means there’s an update. Expand Orbit and the dot moves to the caret beside **Orbit**. Choose **Review** at the bottom of the panel to see the new build and decide when to install it.

When you’re up to date, the planet stays visible and the dot and update strip disappear. Quick actions now sit at the top of the panel.

### Check on launch

Orbit checks when it starts and once a day while running. If you’ve turned off automatic checks, that preference stays off. You can change it under **Orbit → Updates**. Installing automatically on quit is a separate option.

**Check for Updates…** brings the updater forward. If another check is busy, Orbit waits briefly and tells you if it can’t start a new one. The review menu includes the build number so you can tell patch releases apart.

### Get this update

Open the menu to the left of the notch and choose **Check for Updates…**. You can also [download the disk image](https://getorbitmac.com/#install) or run `brew upgrade --cask yifan117/tap/orbit`.

If something looks wrong, send your macOS version and Orbit build through **Tools → Suggestions**.

---

# Orbit 0.2.6 Beta 16.1

Build 29 · Apple silicon · macOS 14 or later

### A more reliable menu bar

Click the caret, then the pencil to edit your shortcuts. Orbit now looks for running menu bar apps and more macOS controls, including Now Playing and Fast User Switching. Discovery and placement depend on the permissions and controls available on your Mac.

- Orbit removes its duplicate shortcut when it recognises an app’s own menu bar icon.
- Moving an app to **Overflow** keeps it in the drawer when its menu bar icon disappears. Choose **Bar** to bring it back.
- The bundled Orbit Utilities companion now hides and restores its own icon when you move it.
- A lock marks items such as Control Centre and Clock when macOS doesn’t offer a placement switch.

### Update and send feedback

Choose **Check for Updates…** in the Orbit menu or run `brew upgrade --cask yifan117/tap/orbit`. If Orbit Utilities was open during the update, quit and reopen it from Orbit’s Tools tab.

If an icon is missing, appears twice or won’t move, open **Tools → Suggestions**. Include the app name, your macOS version and which direction you tried.

The [Beta 16 features and limitations](https://github.com/yifan117/yq-orbit/releases/tag/v0.2.6-beta.16) still apply.

---

# Orbit 0.2.6 Beta 16

Build 28 · Apple silicon · macOS 14 or later

Open the Orbit menu beside the notch and choose **Check for Updates…**. If you use Homebrew, run `brew upgrade --cask yifan117/tap/orbit`.

### Put your favourite tools on the bar

Choose **Customize quick actions…** to pin up to five tabs or tools. Use the arrows or drag to reorder them. Everything else stays in More or Tools.

### Plan across cities and calculate as you type

In **World clocks**, pick a date and slide through the day to see everyone's local time. In **Math pad**, give an amount a name and use it on the next line. Edit the first value and the calculations below it update.

### Work with text on your Mac

**Text cleanup** saves reusable steps such as sorting and removing duplicates. **Dev tools** formats JSON, converts timestamps, encodes text, generates UUIDs and calculates hashes. **Compare text** highlights changes between two drafts. All five new tools work locally. Press Control–Option–K to find one.

### Control your audio

Pin **Audio** to choose an output or microphone and adjust supported levels. The optional Utilities workspace adds per-app mixing, ten-band EQ, headphone correction, output groups and Audio Unit effects. Enable processing separately. macOS may ask for permission. Hardware controls depend on the device.

### Reliability and beta limits

Hidden panels now scroll to the selection without waiting for an animation. Audio setup imports check file type and size before decoding. Plug-in failure can fall back to unprocessed sound.

The new audio workspace is experimental. External hardware, third-party plug-ins and live capture need broader testing. This build does not register Utilities actions with Shortcuts. If you notice an issue, open Tools → Suggestions and include the steps that triggered it.

---

# Orbit 0.2.4 Beta 14.1

Build 24 · Free open beta · 17 December 2026 · Apple silicon · macOS 14 or later

You can now support Orbit directly from the app. Choose **Buy me a coffee** from the Orbit menu or below Suggestions in Tools to open the creator page in your browser.

Support is optional. All features and updates remain free and open source. No account or payment is required to use Orbit.

Existing preferences and macOS permissions are preserved. This update builds on Beta 14; the Utilities integration remains in development.


---

# Orbit 0.2.4 Beta 14

**Free open beta · Build 23 · 17 December 2026 · Apple silicon · macOS 14 or later**

Orbit is now part of the free, open-source app suite from YQ Software Solutions.

- Open the app without purchasing a licence, signing in or activating a Mac.
- Receive signed updates with the same features available to everyone.
- Explore the source and contribute suggestions on GitHub.
- Support development optionally with US$5 once or US$5 per month through YQ Software Solutions.

Earlier receipts and purchase records remain available. Contact support@getorbitmac.com about an earlier payment. Existing settings and macOS permissions are preserved.

Music and Focus controls now adapt to the panel size. Shelf stays open while you move files between apps and closes when you use the caret.

Download the signed, notarised build at https://getorbitmac.com/api/free-download.

---

# Orbit 0.2.3 Beta 13

**Paid open beta · Build 22 · 15 December 2026 · Apple silicon · macOS 14 or later**

### Work and break timers

In **Focus**, choose a preset or use **Set** to pick any duration from 1 to 120 minutes. Choose **Break** for a separate timer of up to 60 minutes. Orbit remembers both durations on this Mac. Start each timer when you’re ready. Only completed Focus sessions count towards your streak.

### AirDrop from Shelf

Open the **…** menu beside a file in **Shelf** and choose **AirDrop…** to pick a recipient in macOS. Choose **Copy path** to paste the file’s location into another app.

### Fixes

- Pausing and resuming now preserves fractions of a second, even in the last second of a timer.
- **Stats & stopwatch** now opens a separate window when you use it from a detached Focus panel.
- Long countdowns use a shorter label beside the camera.

### Get the update

In Orbit, choose **Check for Updates…** from the Orbit menu. If you’re using Beta 11 or earlier, download the latest version from [your Orbit account](https://account.getorbitmac.com/#licence). The update is included with your licence for this Mac.

---

# Orbit 0.2.2 Beta 12

**Paid open beta · Build 21 · 14 December 2026 · macOS 14 or later · Apple silicon**

Get Orbit from your [Orbit account](https://account.getorbitmac.com/#licence). A lifetime licence costs US$7.99 for one Mac, including future updates. Activation stays with that Mac. [Terms and refunds](https://getorbitmac.com/terms/)

### Updates in the Orbit menu

Orbit checks for updates daily after activation. When a new version is available, look for a small dot on the left side of the notch. Open the Orbit menu to review the update, or choose **Check for Updates…** at any time.

To download updates in the background, choose **Updates → Install automatically on quit**. It’s off by default. With it enabled, Orbit waits for you to quit before installing. Prefer to check manually? Turn off **Check daily**.

### Closing the notch

Click the upward caret to close Orbit, even while your pointer is over the notch. To reopen it, click the notch or move away and hover again.

### Updating from an earlier beta

Apple has notarised this build. Upgrading from Beta 11 or earlier requires one manual installation. Your licence stays active on the same Mac.

When switching from a locally signed beta, macOS may ask for Keychain access again. Confirm you’re opening the new copy of Orbit. If **Menu bar shortcuts** shows **Allow access…**, [refresh Orbit’s permission](README.md#sync-with-macos) to resume automatic icon placement.

# Orbit 0.2.2 Beta 11

**Release candidate · Build 19 · 14 December 2026 · macOS 14 or later · Apple silicon**

### A steadier notch

When you move the pointer away, Orbit now folds back into the notch without briefly blinking. The controls stay in place until the panel finishes closing, even if you move the pointer back during the animation.

### Sign-in emails

Look for sign-in codes from **Orbit** at `orbit@getorbitmac.com`. Replies go to `support@getorbitmac.com`. Your account email and licence stay the same.

# Orbit 0.2.2 Beta 10

**Local activation preview · Build 18 · 14 December 2026 · macOS 14 or later · Apple silicon**

### One licence per Mac

Orbit now shows the Mac you’re about to activate. Each US$7.99 lifetime licence stays with that Mac and includes future updates. Reinstalling on the same Mac is free. For another or replacement Mac, buy a separate licence from your Orbit account. You can see all your activated Macs under **Devices**.

Activate online once, then use Orbit offline for up to seven days after each successful licence check. Signing out ends your session and keeps your licence linked to its original Mac.

### Signing in

Use ⌘V to paste the code from your email. If you enter an incorrect code, Orbit clears the field so you can try again without requesting a new email.

This locally signed preview uses the customer activation flow. Public sales and downloads remain closed.

# Orbit 0.2.2 Beta 9

**Private beta · [Build 17](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.9) · 14 December 2026 · macOS 14 or later · Apple silicon**

### ZIP exports

When you compress one file from Shelf, the ZIP now opens directly to that file. The name of the folder it came from stays private. Compressing a folder still keeps its name and contents together.

### Updating

Existing ZIPs stay as they are. To share a fresh copy, open Shelf, choose the ellipsis beside the original file and select **Create ZIP**.

This private build is locally signed and hasn’t been notarised. You may need to [refresh menu bar access](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.9/README.md#sync-with-macos) after updating. Public downloads and sales remain closed.

[Changes since Beta 8](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.8...v0.2.2-beta.9)

---

# Orbit 0.2.2 Beta 8

**Private beta · [Build 16](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.8) · 14 December 2026 · macOS 14 or later · Apple silicon**

### More accurate readings

**System stats** waits for a second reading before showing CPU and network activity. A dash means a reading is unavailable. A zero means Orbit measured no activity. **Devices** now tells you when macOS reports no battery levels.

**AI usage** handles repeated message updates and alternative token field names without counting them twice. If a replacement import fails, Orbit clears the previous total for that provider. The other providers keep their totals.

### Media fixes

- Visualizer clears the last frame when you stop. If capture fails, you can start again from the same button.
- Lyrics clears the previous lines when a different artist plays a song with the same title. If Orbit can’t read the selected file, it explains which format to choose.
- Mirror returns to its start button when no camera is available.

### Updating

This private build is locally signed and hasn’t been notarised. After updating, you may need to [refresh menu bar access](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.8/README.md#sync-with-macos). Sales and public downloads remain closed.

[Changes since Beta 7](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.7...v0.2.2-beta.8)

---

# Orbit 0.2.2 Beta 7

**Private beta · [Build 15](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.7) · 14 December 2026 · macOS 14 or later · Apple silicon**

### Share an idea before you buy

Anyone with a free YQ account can now [suggest a feature for Orbit](https://accounts.yqsoftwaresolutions.com/#suggestions). If you’re using the private beta, open **Tools → Suggestions** and sign in with the eight-digit code we send to your email.

You can follow your requests in **My apps → Suggestions** on the web. We include your verified email with each suggestion so we can reply.

### Updating

Feedback access is separate from your Orbit licence. If you already own Orbit, your licence stays the same. Beta 6 users can send suggestions on the web or update to Beta 7 to use a free account in the app.

This private build is locally signed and hasn’t been notarised. After updating, you may need to [refresh menu bar access](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.7/README.md#sync-with-macos). Sales and public downloads remain closed.

[Changes since Beta 6](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.6...v0.2.2-beta.7)

---

# Orbit 0.2.2 Beta 6

**Private beta · [Build 14](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.6) · 14 December 2026 · macOS 14 or later · Apple silicon**

### One YQ account

You can now [create a free YQ account](https://accounts.yqsoftwaresolutions.com/) with your email address. Enter the eight-digit code within ten minutes. The same account will work across YQ apps, with a separate licence for each purchase.

### Suggestions and devices

- Open **Tools → Suggestions** to sign in with YQ. If you have an Orbit licence, you can send an idea and follow its status in **My apps and suggestions**.
- Under **Devices** on the web, you can sign out a Mac or browser you no longer use. The change takes effect the next time that session contacts YQ.

### Updating

The private beta still runs without a purchase. Sales and public downloads remain closed. This build is not notarised. After updating, you may need to [refresh menu bar access](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.6/README.md#sync-with-macos).

[Changes since Beta 5](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.5...v0.2.2-beta.6)

---

# Orbit 0.2.2 Beta 5

**Private beta · [Build 13](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.5) · 14 December 2026 · macOS 14 or later · Apple silicon**

### Clipboard privacy

If you use Clipboard history, Orbit now clears the list and pauses capture when the display sleeps or your session becomes inactive. When you return, Orbit skips anything copied during the pause. History is still off by default.

### Account and file handling

- Sign-in codes are masked. Signing out clears this Mac’s session even if the server is unreachable. An offline sign-out cannot confirm remote revocation.
- Saved idle animations go through the same checks as new imports. If an older animation no longer loads, choose a vector animation with no external assets.
- Orbit checks the opened file’s type and size before importing lyrics, animations or usage reports.

### Updating

This private beta runs without a purchase. Live account access and sales remain closed. You may need to reconnect your music player or [refresh menu bar access](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.5/README.md#sync-with-macos) after updating.

[Changes since Beta 4](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.4...v0.2.2-beta.5)

---

# Orbit 0.2.2 Beta 4

**Private beta · [Build 12](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.4) · 14 December 2026 · macOS 14 or later · Apple silicon**

### Choose what stays awake

Open **Awake** and use **Keep display on** to choose how your Mac handles an idle screen. Leave it on for a presentation or turn it off to let the screen go dark during a long export.

- The switch starts on. Orbit remembers your choice for the next session.
- Change the setting while a timer is running. The Mac stays awake and the timer keeps its original end time.
- The panel shows whether the display can sleep. Orbit checks its power requests when the display turns off or back on.

### When a session ends

Stop, manual sleep, closing the lid into sleep, shutdown and restarts still end Awake. A normal launch starts with Awake off. Screen locking follows your Mac’s settings.

### Updating

This local beta may require renewed approval for menu bar sync. See [Sync with macOS](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.4/README.md#sync-with-macos) if prompted.

[Changes since Beta 3](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.3...v0.2.2-beta.4)

---

# Orbit 0.2.2 Beta 3

**Private beta · [Build 11](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.3) · 14 December 2026 · macOS 14 or later · Apple silicon**

### Share an idea

Find **Suggestions** at the bottom of Tools or press **Control–Option–K** and search for “feedback”. The new tile fits alongside all 24 existing tools. Drafts stay in memory when you switch tabs or detach the panel.

### Account preview

The [Orbit website](https://getorbit-mac.netlify.app/#suggestions) and Mac app now include a sign-in flow for buyers. When sales open, use your checkout email and a one-time code to verify your purchase. Suggestions will include your verified email so the team can reply.

**Availability.** Live sign-in and delivery are pending mail and billing setup. You can continue using this private beta without a purchase.

### Updating from Beta 2

This local build may require fresh macOS approval for menu bar sync. Your saved placements are preserved. See [Sync with macOS](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.3/README.md#sync-with-macos) if prompted.

[Changes since Beta 2](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.2...v0.2.2-beta.3)

---

# Orbit 0.2.2 Beta 2

**Private beta · [Build 10](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.2) · 14 December 2026 · macOS 14 or later · Apple silicon**

### Keep Spotify connected

Switch to Music and back to Spotify without pressing **Connect Spotify** again. Orbit restores your track and playback controls immediately, then checks the player for updates. Clicking the selected player again keeps the connection open.

- **Disconnect** affects only the selected player. You can connect Spotify and Music independently.
- Only the selected player updates while a Music or Lyrics panel is visible. Switching players never opens the other app automatically.
- Orbit remembers connections in memory for the current session. Quitting Orbit clears them.

### Updating from Beta 1

This locally signed build may need fresh macOS approval for menu bar sync. If the shortcut editor shows **Allow access…** even with Orbit enabled, [refresh the installed copy’s permission](https://github.com/yifan117/Orbit/blob/v0.2.2-beta.2/README.md#sync-with-macos). Existing placements stay saved.

[Changes since Beta 1](https://github.com/yifan117/Orbit/compare/v0.2.2-beta.1...v0.2.2-beta.2)

---

# Orbit 0.2.2 Beta 1

**Private beta · [Build 9](https://github.com/yifan117/Orbit/releases/tag/v0.2.2-beta.1) · 14 December 2026 · macOS 14 or later · Apple silicon**

### A quicker Shelf

Drop a batch of files onto Shelf and Orbit adds them in one update. The counter shows how many of the 24 slots are in use. In a local test with all 24 slots full, opening Shelf took 10 ms of layout work on average, down from 36 ms. [See how we measured it](docs/qa-0.2.2-beta.1.md).

### Improvements

- **Smaller screens.** Orbit fits the notch panel, detached tabs and shortcut editor to the available space. Your preferred panel size returns when there’s room.
- **Menu bar.** A clock marks each pending move. Hover over it to see the destination. The editor keeps the last confirmed placement until macOS accepts the change.
- **Background activity.** Music and Lyrics share a refresh timer that stops when both views close. Optional Downloads and Desktop monitoring now responds to folder changes in the background.
- **Tools.** Launcher, Snippets, Calendar and Reminders show how to get started when there’s nothing to display.

### Fixes

- Detached Tools keeps its own search and navigation when you switch tabs in the notch.
- Prompter stops scrolling at the end of a note and can replay from the top.
- Awake shows the end date for sessions that run past midnight.
- System stats shows zero network traffic as 0 B/s and labels memory in GiB.

### Before updating

This beta is ad hoc signed for local testing. Developer ID signing and notarization are pending. If macOS blocks the download, use the [local build instructions](README.md#build-on-macos).

An update can invalidate menu bar access even when the switch still looks enabled. Open the shortcut editor and choose **Allow access…**. On macOS 27, look for **Device Control and Data Access**. Earlier versions call it **Accessibility**. [Refresh Orbit’s approval](README.md#sync-with-macos), then review pending moves and choose **Sync now**.

[Changes since 0.2.1](https://github.com/yifan117/Orbit/compare/v0.2.1...v0.2.2-beta.1)

---

# Orbit 0.2.1 · Permission handoff

**Private preview · [Build 8](https://github.com/yifan117/Orbit/tree/v0.2.1) · 14 December 2026 · macOS 14 or later**

### Menu bar permissions

- **Allow access…** closes the drawer before opening System Settings. Repeated clicks no longer launch competing permission requests.
- The editor checks the running copy of Orbit for permission changes. Select **Sync now** when ready to apply pending placements.
- If an earlier build is still listed, **Show Orbit in Finder** identifies the installed copy. **Check again** verifies approval without opening another window.

On macOS 27, look for **Device Control and Data Access** under **Privacy & Security**. Earlier versions use **Accessibility**. Local builds may need fresh approval after an update.

---

# Orbit 0.2.0 · Desktop tools

**Private preview · [Build 7](https://github.com/yifan117/Orbit/tree/v0.2.0) · 14 December 2026 · macOS 14 or later**

Open **Tools** or press **⌃⌥K** to search 24 utilities from the notch. Right-click a tab to keep it in a separate panel while you work.

### Highlights

- Pin apps, run Apple Shortcuts, jot down a note or scroll it as a teleprompter. Add reminders and check the next seven days on your calendar.
- Keep files on Shelf across launches. Capture a selection, sample a colour, create a ZIP, convert images or export the first ten seconds of a video as a GIF.
- Find copied text, file names and text recognised in images with optional clipboard history. Save reusable snippets and retrieve them by name.
- Check a seven-day focus chart, start a stopwatch, switch audio outputs and see live CPU, memory and network activity.
- Load timed lyrics, preview your camera, visualise system audio or open a local terminal. Resize the panel and customise the idle animation in **Tools → Appearance**.

### Fixes

- The overflow drawer now finishes opening reliably when a hover or click reverses a fade.

### Before updating

Shell sessions end when you leave the terminal. Detach the tool before starting a longer session. Notes, snippets and Shelf paths persist locally. Clipboard history and folder monitoring are off by default. You can clear clipboard history by switching it off.

This build is signed for local testing. macOS may ask you to re-enable Accessibility for automatic menu bar placement. Device controls, call actions and alerts depend on hardware, permissions and the controls macOS exposes. See the [tools guide](docs/tools.md) for details.

---

# Orbit 0.1.5 · One home for each icon

**Private preview · [Build 6](https://github.com/yifan117/Orbit/tree/v0.1.5) · 14 December 2026 · macOS**

Each managed item now has two destinations. **Bar** shows the original menu bar icon, and **Overflow** hides it and keeps the shortcut in Orbit’s drawer.

- Right-click a drawer icon and choose **Move to menu bar** to return it. The icon is set to visible even if it was hidden before Orbit managed it.
- Choose **Return all to bar** to empty the drawer, or **Move all to overflow** to move everything into Orbit.
- A pending change leaves the previous placement in place until macOS confirms the move. Interrupted moves can be retried with **Sync now**.
- Existing Bar and Overflow choices carry over. Former Off entries are assigned to Bar and queued for confirmation.

Automatic moves require Accessibility access. If macOS asks again after updating, enable Orbit under **System Settings → Privacy & Security → Accessibility**, reopen the editor and select **Sync now**. This preview remains ad hoc signed for local testing.

---

# Orbit 0.1.4 · Native menu bar sync

**Private preview · [Build 5](https://github.com/yifan117/Orbit/tree/v0.1.4) · 14 December 2026 · macOS**

Orbit can now coordinate its drawer with the visibility controls in **System Settings → Menu Bar**.

- **Bar** uses the original menu bar icon when a matching switch is available.
- **Overflow** hides that icon and keeps a shortcut in the drawer.
- **Off** removes the shortcut and restores the visibility recorded before Orbit took over.
- The editor lists pending changes and offers **Sync now** to retry them. If macOS hides the caret, you can still reach the editor through the Orbit menu at the notch.

### Set up placement sync

Select **Allow access…** in the editor, grant Orbit Accessibility access, then reopen the editor and choose **Sync now**. Without access, you can still arrange shortcuts and adjust original icons manually.

Placement changes can open System Settings. Some apps do not expose a matching switch or may stop providing a menu while hidden. Visibility changes persist after Orbit quits. Select **Off** to release individual items before uninstalling.

This preview is ad hoc signed for local testing. Menu Bar integration was developed against macOS 27.2.1.

---

# Orbit 0.1.3 · Caret controls

**Private preview · [Build 4](https://github.com/yifan117/Orbit/tree/v0.1.3) · 14 December 2026 · macOS**

The overflow drawer now responds across the full menu bar slot. A short hover previews the drawer. Click to keep it open and click again to close it.

- Move between the caret and drawer without losing the preview. Leaving either surface briefly gives you time to reach the other.
- Rapid clicks and interrupted fades cancel stale actions. Opening the shortcut editor keeps it open until you dismiss it.
- Turn off **Open on hover** for click-only behavior. Orbit remembers your choice.
- Select **Move pins to overflow** to free menu bar space without deleting shortcuts. Existing placements stay intact until you change them.
- Reach **Menu bar shortcuts…** from the circular Orbit menu beside the camera, even if the system has hidden the caret.

macOS manages its own overflow indicator. Orbit’s controls affect Orbit shortcuts. This preview remains ad hoc signed for local testing.

---

# Orbit 0.1.2 · Motion and tab transitions

**Private preview · [Build 3](https://github.com/yifan117/Orbit/tree/v0.1.2) · 14 December 2026 · macOS**

The notch now responds as soon as you hover, then opens smoothly from the camera strip. Move away or use the up arrow to watch the controls retract.

- Slide between Music, Shelf, Focus and Awake in the direction of the selected tab. The selection highlight travels with you.
- See a subtle highlight over tabs, timer presets and overflow shortcuts. The overflow drawer fades in and out.
- Reopen the panel while it’s closing without waiting for the animation to finish.
- Enable **Reduce motion** in macOS Accessibility settings for immediate transitions and static hover feedback.

Animations run only during interaction. This release adds no background timers, dependencies or permission requests. The build remains ad hoc signed for local testing.

---

# Orbit 0.1.1 · Camera alignment

**Private preview · [Build 2](https://github.com/yifan117/Orbit/tree/v0.1.1) · 14 December 2026 · macOS**

Orbit now sits flush with the top edge of the display. The compact view wraps around the camera, freeing the space below the menu bar.

- Hover over the notch or click either side to expand Orbit. Use the arrow on the right to collapse it.
- See your Awake status at a glance. The pill sits to the left of the camera and the remaining time or ∞ appears to the right.
- The panel stays centered on the camera as it expands. If you use Reduce Motion, the controls appear immediately.
- On displays without a camera cutout, Orbit uses the top center of the menu bar.

This update requires no additional permissions. Verified on a 14-inch MacBook Pro running macOS 27.2.1. The preview is ad hoc signed for local testing. External display placement has automated geometry coverage and still needs hardware testing.

---

# Orbit 0.1.0 · First macOS preview

**Private preview · [Build 1](https://github.com/yifan117/Orbit/tree/v0.1.0) · 14 December 2026 · macOS**

Orbit brings four everyday controls to the top of your Mac’s display. Hover over the notch to get started, or click beside it to keep the panel open.

## Highlights

- **Keep your Mac awake** for a preset interval, a custom duration up to 99 hours 59 minutes, or indefinitely. The pill indicator shows when a session is active. Your display can still turn off, and manual sleep, shutdown and update restarts remain available.
- **Organize menu bar shortcuts** with individual Bar, Overflow and Off choices. Hover over the caret for quick access or click to keep the drawer open. When the drawer is empty, the caret stays available and shows “Nothing to show.”
- **Run a focus timer** with four interval choices, pause and resume controls, and a completion sound. Focus runs independently of Awake.
- **Control Music or Spotify** from the notch. Connect a player to see the current track, skip, pause or seek.
- **Carry files between windows** with a temporary shelf for up to 24 files or folders. Quitting clears the shelf and preserves the originals.

## First launch

Orbit opens in the menu bar. Awake starts off. Select the pill tab, choose a duration and press **Start** when you need it. To arrange shortcuts, open the caret and choose the pencil.

Automation is requested when connecting a music player. Accessibility is optional and only needed for **Prefer original status menus**. You can use regular app shortcuts without granting it.

## Compatibility and known limitations

- The deployment target is macOS 14. This preview was tested on Apple silicon running macOS 27.2.1.
- Placement applies to Orbit shortcuts. Manage original icons in macOS or the owning app. If Orbit cannot open a compatible status menu, it opens the app instead.
- Awake sessions end on sleep or quit and do not carry over to the next login. Closing the lid can still put the Mac to sleep.
- This build is ad hoc signed for local testing. Developer ID signing and notarization are pending. Use the repository build instructions for a new installation.
