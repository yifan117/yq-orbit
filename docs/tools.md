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
- **AI usage** summarises one selected file per provider for the current view. Import again to refresh. A failed import clears that provider’s last count. Supported inputs include Codex cumulative token records, Claude Code message usage, JSON rows with total_tokens or totalTokens, and simple unquoted CSV exports with a Total Tokens column. Files are limited to 16 MB. Totals describe the chosen data and may differ from a provider's bill or quota. Orbit does not read login tokens or contact providers.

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

The desktop interface is in English. Mac Lock Screen widgets, live provider account integrations and full keyboard interception are outside this build. Protected operations require separate permissions. Review access under **System Settings → Privacy & Security**. Return managed menu icons to Bar before removing Orbit.

SwiftTerm and Lottie are pinned in the package manifest. The app includes their licences and notices for embedded components under Contents/Resources.
