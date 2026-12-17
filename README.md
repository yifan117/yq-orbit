# Orbit by YQ Software Solutions

Free, open-source tools for your Mac’s notch. Control music, hold files between apps, run Focus and break timers, and keep a task awake. Install only on Apple silicon with macOS 14 or later.

**0.2.4 Beta 14 · Build 23**

[Download the signed app](https://getorbitmac.com/api/free-download) · [Website](https://getorbitmac.com/) · [YQ Software Solutions](https://yqsoftwaresolutions.com/) · [Support the suite](https://yqsoftwaresolutions.com/#support)

<p><img src="docs/screenshots/music.png" width="48%" alt="Music controls"><img src="docs/screenshots/shelf.png" width="48%" alt="Shelf holding files"></p>
<p><img src="docs/screenshots/focus.png" width="48%" alt="Focus timer"><img src="docs/screenshots/tools.png" width="48%" alt="Tools"></p>

## Free for everyone

No purchase or account is required to run Orbit. Everyone receives the same features and updates. Accounts are optional for suggestions.

If Orbit saves you time, you can support development with US$5 once or US$5 per month. Monthly contributions renew until cancelled. Supporters get priority support, and I give their feature suggestions extra consideration when planning updates. All app features and updates stay free for everyone. Manage or cancel future renewals online at https://getorbitmac.com/support/manage/. Business sponsorship is separate and agreed before payment.

## Utilities integration candidate

Branch `codex/utilities-parity` adds the optional [YQ Utilities](Utilities/README.md) companion. Its 81-module source catalog is mapped in [capability parity](docs/capability-parity.md). This is an unreleased Beta 15 candidate; the public feed remains Beta 14.

Build `Utilities/` first, export `Utilities/build/YQUtilities --orbit-catalog > Resources/UtilitiesCatalog.json`, then run `ORBIT_WITH_UTILITIES=1 Scripts/build.sh`. Choose a signing identity explicitly as with any distribution build. The companion never starts with Orbit and requires separate optional macOS approvals.

## Build on a Mac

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

Scripts/build.sh builds and signs the app. Set SIGN_IDENTITY to your own Developer ID identity and ORBIT_TEAM_ID to your Apple team. Scripts/notarize.sh uses your Keychain notary profile. Scripts/prepare-update.sh creates a signed Sparkle feed and ZIP after acceptance and stapling. Do not modify a signed feed. A local build never deploys a website.

Official release signing keys are not included. Forks need their own identity and update feed.

## Contributing and security

Read CONTRIBUTING.md, SUPPORT.md and SECURITY.md. Bug reports and concrete examples of a workflow you want to improve help shape the roadmap. Send security reports privately to support@getorbitmac.com.

## Licence

GPL-3.0-or-later applies to Orbit source. Keep third-party notices under Resources/Licenses and the embedded dependency notices. Names and logos identify the official project. See TRADEMARKS.md.
