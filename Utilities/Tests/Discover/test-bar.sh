#!/bin/bash
# Pass the standalone DiscoverBuiltIn declaration as the only argument.
set -eu
contract=${1:?Supply the path to the DiscoverBuiltIn contract}
[[ "$contract" = /* ]] || contract="$PWD/$contract"
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/orbit-bar.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Keep the actual editor entry point and state machine. Replace panel rendering,
# theme and companion IPC so this fixture needs neither a desktop nor a live app.
cat > "$tmp/Host.swift" <<'SWIFT'
import SwiftUI

let peach = Color.orange, secondaryInk = Color.gray, panelBlack = Color.black
extension View { func orbitHover() -> some View { self } }

@MainActor final class OrbitUtilities {
    static let shared = OrbitUtilities()
    static let identifier = "test.companion"
    let caretPlacementCompanion: NSRunningApplication? = nil
    func applyCaretPlacement(_ placement: Placement) async -> Bool {
        fatalError("Unexpected companion write")
    }
}

@MainActor final class EditorHost {
    var anchoredToNotch = false
    var interaction = DrawerInteraction()
    func dismissTransientPanels() { drawerEvent(.dismiss) }
    func drawerEvent(_ event: DrawerInteraction.Event) { interaction.handle(event) }
SWIFT
sed -n '/^  func editFromNotch() {$/,/^  }$/p' Sources/Orbit/OrbitApp.swift >> "$tmp/Host.swift"
echo '}' >> "$tmp/Host.swift"

swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$tmp/modules" \
    "$contract" Utilities/Sources/YQUtilities/Discover/DiscoverBar.swift \
    Sources/Orbit/{Shortcuts,PlacementSync,MenuBarSettings,DrawerInteraction}.swift \
    "$tmp/Host.swift" Utilities/Tests/Discover/DiscoverBarTests.swift -o "$tmp/check"
"$tmp/check"
