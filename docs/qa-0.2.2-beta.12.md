# Orbit 0.2.2 Beta 12 · Build 21

14 December 2026 · Apple silicon · macOS 14 or later · Paid open beta

## Notarisation and installation

Apple accepted Build 21 with zero reported issues. The submission report matched both the uploaded ZIP digest and the Orbit executable. After stapling, Gatekeeper reported “Notarized Developer ID” for the app, the extracted archive and the installed copy. The published feed matches the signed candidate. The customer ZIP is delivered through the licensed account endpoint.

| Artifact | Verification |
| --- | --- |
| Apple submission | `e46ec21e-fd3e-43db-ac21-d863d27d8b04` |
| Installed CDHash | `9c85f59706f221130b4800b30f1ca63ce6c8c795` |
| Stapled ZIP SHA-256 | `0ffe248e251c1f97d8485f3b5bf779055d47b7f1181ea78374c1c8966824e508` |

On the release Mac, the upgrade from Beta 10 restored the signed-in licence. After restarting the existing indefinite Awake session, macOS confirmed both sleep assertions. All five tabs opened, Suggestions recognised the account, and Check for Updates reported the current version. The installed caret stayed closed with the pointer above it in two separate cycles. Clicking in the same place reopened the compact notch. All eight saved placement choices survived the upgrade. The new signing identity required fresh macOS access for automatic placement.

## Menu bar placement

After the stale permission was removed and the installed signed app was added in Device Control and Data Access, Orbit reported access granted. All eight shortcuts completed a round trip between the menu bar and overflow on the release Mac. After each of the 16 moves, the macOS Menu Bar visibility controls and the open Orbit drawer showed exactly one placement per item.

The original layout was restored with Battery and SoundSource in the menu bar and Sound, Bluetooth, Wi-Fi, ChatGPT, Raycast and Rectangle in overflow. Orbit recorded eight native controls, zero extra pinned icons and zero pending moves.

## Closing the notch

The regression test reproduced the original failure when the window resized under a stationary pointer. On Build 21, the desktop harness sent mouse-down and mouse-up events to the caret in the running AppKit window. Orbit stayed closed through three simulated exit and entry pairs, then correctly reopened on a fresh hover. A second click closed it again and a click on the compact header reopened it. The test also covered interrupted animations, the overflow drawer, detached panels, tabs, tools and Awake. The layout audit rendered 78 configurations. All 475 animation samples retained the black camera background.

## Update behaviour

- An isolated macOS test app compiled with Orbit’s update controller and Sparkle 2.11.0 retrieved an independently signed local test feed. With automatic installation disabled, it announced version 2.0 and requested only the feed. With automatic installation enabled it downloaded the ZIP, staged it and installed version 2.0 after version 1.0 quit. Testing the same feed after modifying the archive left version 1.0 installed. Sparkle logged a signature failure before extraction.
- In the first local test the ad hoc host used helpers from a Developer ID build. Sparkle correctly rejected the mismatched team. The isolated test passed with matching ad hoc signatures throughout. The release app, Sparkle framework, Autoupdate, Updater and both XPC services each report the same Apple Developer team. The local test is separate from a production upgrade.
- The deployed empty appcast matched the signed source byte for byte and passed Sparkle verification. The public update download endpoint returned HTTP 401 without a ticket. It also checks session expiry, assignment, purchase, publication status and checksum. A signed release in the app repo alone cannot trigger an update.

### Signed Build 20 to Build 21

A separate Build 20 installation upgraded to Build 21 on quit through Sparkle on a private loopback channel. A test driver signed by the same developer team consumed the signed release feed. It checked the production enclosure URL and obtained the exact ZIP through the account update handler with a locally issued ticket and simulated purchase. The first attempt with an ad hoc driver failed the team check. Neither signed Orbit bundle was modified for the test.

The upgraded copy reported CDHash `9c85f59706f221130b4800b30f1ca63ce6c8c795`. Stapling, Gatekeeper and macOS pre-distribution checks passed. The same checks passed on a fresh extraction from the account download handler using a simulated checkout. The original installed app and its active Awake assertions stayed in place.

## Coverage and outstanding checks

Both phases of the local two-Mac checkout test passed all 86 Mac tests, including the download ticket and Sparkle delegate checks. The staged website passed 59 tests, including licence revocation, receipt history and authenticated updates. The test used simulated payments and one simulated Mac. See [the notch regression report](qa-0.2.2-beta.11.md) for the camera cap and menu checks.

## Production verification

The Orbit account opened a live US$7.99 Stripe Checkout session and returned without a payment. The owner licence downloaded the exact signed ZIP. Extracting in Downloads with quarantine intact passed strict code signing checks, stapling, Gatekeeper and syspolicy_check. Extraction into a file-provider-managed Documents directory added Finder metadata that failed strict codesign inspection there. Gatekeeper still accepted that copy.

The public update feed matched the signed Build 21 XML. Stripe sandbox receipts showed Orbit and the support address on both the payment and full refund. The production payment, email delivery and fresh installation on a separate physical Mac remain unverified.
