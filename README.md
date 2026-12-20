# Orbit by YQ Software Solutions

Free, open-source tools for your Mac’s notch. Control music, hold files between apps, run Focus and break timers, and keep a task awake. Install only on Apple silicon with macOS 14 or later.

**0.2.12 Beta 22 · Build 45** · [Notch and playback controls](docs/releases/beta-22.md)

[Download the signed app](https://getorbitmac.com/api/free-download) · [Release log](https://getorbitmac.com/releases/) · [Website](https://getorbitmac.com/) · [YQ Software Solutions](https://yqsoftwaresolutions.com/) · [Buy me a coffee](https://buymeacoffee.com/yqsoftwaresolutions)

<p align="center">
  <img src="docs/screenshots/music.png" width="48%" alt="Spotify playback controls and album artwork in the Music tab">
  <img src="docs/screenshots/shelf.png" width="48%" alt="Shelf holding Storyboard.pdf and Outline.txt between apps">
</p>
<p align="center">
  <img src="docs/screenshots/focus.png" width="48%" alt="Focus timer with a duration slider and four presets">
  <img src="docs/screenshots/awake.png" width="48%" alt="Awake set to one hour with Keep display on selected">
</p>

## AI usage

Open **Tools → All tools → AI usage** to check your ChatGPT and Claude allowances and reset times. Turn on local history to compare daily token counts and estimated API costs. Each provider is optional. See [supported accounts, data sources and estimates](docs/tools.md#ai-usage).

## Orbit Utilities

Open **Tools → All tools → Orbit Utilities → Open My tools** to choose from 68 optional tools. Choose **Orbit** in the Utilities sidebar to customise the notch. Your picks appear in **My tools**. Use **By task** to find tools for a video call or press **⌘K** to search by name.

<p align="center">
  <img src="docs/screenshots/utilities-menu.png" width="37%" alt="Orbit Utilities menu with Stay awake presets and a Toolbox tab">
  <img src="docs/screenshots/my-tools.png" width="59%" alt="My tools with Snap windows, Clipboard history, App volume and Stay awake">
</p>

[Explore Orbit Utilities](Utilities/README.md) · [See the menu bar settings](docs/screenshots/menu-bar.png) · [Read the Beta 18.2 notes](docs/releases/beta-18.2.md)

To share feedback, expand the notch and choose **Orbit → Suggestions…**. You can also open **Tools → Suggestions**.

## Free for everyone

No purchase or account is required to run Orbit. Everyone receives the same features and updates. Accounts are optional for suggestions.

Open Orbit’s menu or scroll below Suggestions in Tools to find **Buy me a coffee**. If Orbit saves you time, you can support development with US$5 once or US$5 per month. Monthly contributions renew until cancelled. All app features and updates stay free for everyone. Manage or cancel future renewals online at https://getorbitmac.com/support/manage/.

## Install

Download the [signed, notarised disk image](https://getorbitmac.com/api/free-download), open Orbit.dmg, then drag Orbit into the Applications shortcut in its window. Eject the disk image after copying and open Orbit from Applications. Browsers may require you to open the downloaded file manually. Or install the same app through the publisher Homebrew tap:

```sh
brew install --cask yifan117/tap/orbit
```

See [all installation options](https://getorbitmac.com/#install) and the [tap README](https://github.com/yifan117/homebrew-tap) for updates, uninstalling and existing manual installations. This is a publisher tap, separate from Homebrew’s central cask repository.

## Customise Orbit

Click either side of the notch to open Orbit. Click the up arrow to close it. To open it by hovering as well, turn on **Settings → Open notch on hover**. The menu bar drawer has its own hover setting.

Open the **gear** beside the tabs to choose a highlight colour, resize the panel or configure updates. In **Tools → Edit tools**, choose your favourites. **All tools** and search still include the rest. Click a pin to add a tool as a tab. If the bar is full, choose the tab to replace. Drag to reorder in **Edit tabs**.

<p align="center">
  <img src="docs/screenshots/tools-coffee.png" width="48%" alt="Tools with pinned favourites, search, Suggestions and Buy me a coffee">
  <img src="docs/screenshots/settings.png" width="48%" alt="Orbit settings with highlight colours, a custom colour picker and panel size controls">
</p>

Focus and Break show presets and the duration slider together. Use the minus and plus buttons for one-minute adjustments. [Read the Beta 17 notes](docs/releases/beta-17.md).

In **Awake**, turn on **With lid closed** for one session on a supported MacBook. Plug in first and wait for the support check to finish before closing the lid. Use a hard, well-ventilated surface and keep the Mac out of bags. Unplugging, high temperatures, stopping Awake or quitting Orbit turns the option off. Only the regular Awake session resumes on relaunch. macOS can still put the Mac to sleep.

## Checking for updates

Click the Orbit icon to the left of the notch to open Orbit’s menu. Choose **Release log…** for the full version history. A peach dot on the icon means an update is ready to review. Expand the notch and the dot moves to the caret beside **Orbit**. Choose **Review** at the bottom of the panel or **Orbit → Check for Updates…** at any time.

Orbit checks at launch and daily by default. You can change this under **Orbit → Updates**. Automatic installation on quit is optional. [Read the release notes](docs/releases/beta-16.2.md).

<p><img src="docs/screenshots/update-ready.png" width="404" alt="Expanded Orbit with a peach dot over the menu caret and a Review button below Focus"></p>

## Menu bar fixes in Beta 16.1

Click the caret and then the pencil. Orbit now finds more running menu bar apps, recognises additional macOS items and remembers what you move to Overflow. A lock means macOS does not offer a placement switch. [Read the patch notes](docs/releases/beta-16.1.md).

<p><img src="docs/screenshots/caret-overflow.png" width="201" alt="Sound, Bluetooth, Wi-Fi and Now Playing in the overflow drawer beside the edit button"></p>

[See the menu bar editor](docs/screenshots/caret-editor.png)

## New in Beta 16

[Read the release notes](docs/releases/beta-16.md) or [try five local tools](docs/tools-27.md). Press Control–Option–K to find World clocks, Math pad, Text cleanup, Dev tools or Compare text. Choose **Customize quick actions…** in the Orbit menu to pin up to five tabs or tools.

Open **Audio** to adjust supported devices. The optional [Orbit Utilities](Utilities/README.md) companion adds an experimental mixer and effects. See the [audio coverage and limits](docs/orbit-audio-parity.md). Enabling audio processing is separate from opening the panel.

## Build on a Mac

Build `Utilities/` first, export `Utilities/build/OrbitUtilities --orbit-catalog > Resources/UtilitiesCatalog.json`, then run `ORBIT_WITH_UTILITIES=1 Scripts/build.sh`. Choose a signing identity explicitly as with any distribution build. The companion never starts with Orbit and requires separate optional macOS approvals.

Install Xcode Command Line Tools and use Swift 5.10 or newer.

```sh
swift build
swift run Orbit
bash Scripts/test.sh
```

The package pins Sparkle, SwiftTerm and Lottie versions in Package.swift. Local builds are for development. The official download is signed and notarised. The app asks for system permissions only when a feature needs them.

In a logged-in desktop session, run these debug checks.

```sh
swift run Orbit --smoke-test
swift run Orbit --audit-ui
swift run Orbit --audit-notch
```

The smoke check simulates UI actions and a sleep notification. It does not put the Mac to sleep. Layout captures can contain local device names, so review them before sharing.

## Releases

Run `bash Scripts/prepare-release.sh` with ORBIT_RELEASE_TAG, SIGN_IDENTITY and ORBIT_TEAM_ID set. It builds and signs the app, notarises and staples it using your Keychain notary profile, creates a signed and notarised drag-to-Applications DMG, and prepares the manual ZIP, a byte-identical dedicated Sparkle update ZIP and the signed Sparkle feed. DMG layout tools are pinned in Scripts/dmg-requirements.txt. Upload **Orbit.dmg**, **orbit-mac.zip**, **orbit-update.zip** and **orbit.xml** to a draft release before publishing. The publisher verifies both installer packages contain the same signed app before updating website download metadata. Homebrew and manual ZIP downloads use orbit-mac.zip. The signed feed points to orbit-update.zip so GitHub can count updater transfers separately. The two ZIP assets must have identical SHA-256 digests. Do not replace published assets or modify a signed feed. A local build never deploys a website.

Every Orbit disk image requires a timestamped Developer ID Application signature for the Orbit team. The image uses a separate installer identifier. To make a signed local image from an already distribution-signed Orbit, Orbit Utilities, Orbit Storage or Orbit Markup bundle, run `bash Scripts/make-signed-dmg.sh "/path/to/Orbit Storage.app" "/path/to/Orbit Storage.dmg"` with the corresponding paths. The helper picks a unique valid identity from Keychain. If multiple certificates are available, set SIGN_IDENTITY to the exact certificate name or fingerprint. The helper rejects ad hoc builds and does not notarise, upload or publish a package. Keep local images private until Apple notarisation, stapling and distribution checks pass.

Run `python3 Scripts/test-dmg-signing.py` to test identity selection and failure handling without signing anything. For independent signature verification use `python3 Scripts/dmg_signing.py "/path/to/Orbit Storage.app" --image "/path/to/Orbit Storage.dmg"`. The Orbit release workflow additionally checks Gatekeeper, the mounted bundle and the expected code hash.

Official release signing keys are not included. Forks need their own identity and update feed.

## Contributing and security

Read CONTRIBUTING.md, SUPPORT.md and SECURITY.md. Bug reports and concrete examples of a workflow you want to improve help shape the roadmap. Send security reports privately to support@getorbitmac.com.

## Licence

GPL-3.0-or-later applies to Orbit source. Keep third-party notices under Resources/Licenses and the embedded dependency notices. Names and logos identify the official project. See TRADEMARKS.md.
