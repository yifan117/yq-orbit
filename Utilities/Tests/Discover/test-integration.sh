#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/Orbit.Discover.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
# Exercise the production URL parser and delegate switch without opening windows.
{
  cat <<'SWIFT'
import Foundation
struct NSApplication {}
enum NSApp { static let modalWindow: Int? = nil }
enum Page: String { case tools, shelf }
enum Tool: String { case clipboard, capture, sound, windows, appearance }
struct QuickBarEditor {
    static let shared = Self()
    func show(_ state: Host) { fatalError("Unexpected editor") }
}
SWIFT
  sed -n '/^enum IslandDestination:/,/^}/p' Sources/Orbit/Utilities.swift
  cat <<'SWIFT'
final class Host {
  var state: Host { self }
  var desktop: Host { self }
  let unlockTime: Int? = nil
  var actions = [String]()
  func palette(tool: Tool? = nil, tab: Page = .tools) { actions.append(tool?.rawValue ?? tab.rawValue) }
  func openTools(_ tool: Tool) { palette(tool: tool) }
  func editFromNotch() { actions.append("editor") }
  func finishSetup() {
SWIFT
  sed -n '/^    didFinishSetup = true$/,/^    }$/p' Sources/Orbit/OrbitApp.swift
  echo '  }'
  sed -n '/^  private var pendingDestination:/,/^  private func navigate(/p' Sources/Orbit/OrbitApp.swift |
    sed 's/private var pendingDestination/var pendingDestination/'
  sed -n '/^  private func navigate(/,/^  }$/p' Sources/Orbit/OrbitApp.swift | tail -n +2
  echo '}'
} > "$tmp/Host.swift"
swiftc -j 2 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$tmp/modules}" -parse-as-library \
    "$tmp/Host.swift" Utilities/Sources/YQUtilities/Core/OrbitAudioRequest.swift \
    Utilities/Sources/YQUtilities/Discover/Discover{Entries,Clipboard,Tiling,Capture,Bar,Shelf,Audio}.swift \
    Utilities/Tests/Discover/DiscoverIntegrationTests.swift -o "$tmp/integration"
"$tmp/integration"
