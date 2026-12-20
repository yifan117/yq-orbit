#!/bin/bash
set -euo pipefail
# Run from the Orbit root. An explicit DiscoverBuiltIn declaration is optional.
tests=$(dirname "$0")
tmp=$(mktemp -d "${TMPDIR:-/tmp}/orbit-discover-clipboard.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

contract=${1:-}
if [[ -z "$contract" ]]; then
  contract="$tmp/DiscoverBuiltIn.swift"
  sed -n '/^struct DiscoverBuiltIn:/,/^}/p' Utilities/Sources/YQUtilities/Discover/DiscoverEntries.swift > "$contract"
  test -s "$contract"
fi

# Redirect every pasteboard access in the test build, including restore and timer polls.
# Set NATIVE_CLIPBOARD_TEST=1 on a Mac with pasteboard service access.
mode=IN_MEMORY
if [[ ${NATIVE_CLIPBOARD_TEST:-0} == 1 ]]; then mode=NATIVE_BOARD; fi
# Compile the host view with its native empty state and inert theme colours.
{
  echo 'import SwiftUI'
  echo 'let peach = Color.orange, secondaryInk = Color.gray'
  echo 'enum OrbitState {'
  sed -n '/nonisolated static func isLocalFile(/,/^  }/p' Sources/Orbit/Sessions.swift
  echo '}'
  sed -n '/^struct EmptyTool: View {/,/^}/p' Sources/Orbit/Productivity.swift
  sed -e 's/NSPasteboard\.general/fixtureBoard/g' \
      -e 's/NSPasteboard = \.general/TestBoard = fixtureBoard/g' \
      -e 's/UserDefaults\.standard/fixtureDefaults/g' Sources/Orbit/Clipboard.swift
} > "$tmp/Host.swift"
if grep -Eq '\.general|UserDefaults\.standard' "$tmp/Host.swift"; then
  echo "Unexpected shared pasteboard or preferences access" >&2
  exit 1
fi
swiftc -D "$mode" -j 2 -parse-as-library -module-cache-path "${CLIPBOARD_MODULE_CACHE:-$tmp/modules}" \
  "$contract" Utilities/Sources/YQUtilities/Discover/DiscoverClipboard.swift \
  "$tmp/Host.swift" "$tests/DiscoverClipboardTests.swift" -o "$tmp/check"
"$tmp/check"

if [[ $mode == NATIVE_BOARD ]]; then
  # Use the real workspace notification selectors on a private center. Exclude player,
  # power, panel and Awake side effects so the fixture cannot affect a live session.
  app=Sources/Orbit/OrbitApp.swift
  {
    echo 'import AppKit'
    echo '@MainActor final class ClipboardHost: NSObject {'
    echo '  let clipboard = ClipboardStore()'
    echo '  var state: ClipboardHost { self }'
    echo '  func restore(_ prefs: UserDefaults) {'
    grep -F 'if prefs.bool(forKey: "history") { clipboard.start() }' Sources/Orbit/Sessions.swift
    echo '  }'
    echo '  func observe(_ workspace: NotificationCenter) {'
    sed -n '/let workspace = NSWorkspace.shared.notificationCenter/,/^    }/p' "$app" | sed '1d'
    echo '    workspace.addObserver('
    sed -n '/#selector(pauseHistory)/,/^    }/p' "$app"
    echo '  }'
    sed -n '/private var screenOff = false/,/@objc func displayChanged()/p' "$app" | sed '$d'
    sed -n '/@objc func suspend()/,/^  }/p' "$app" | sed '/desktop.hide()/d; /state.stopAwake()/d; /closePanels()/d'
    echo '}'
  } > "$tmp/Notifications.swift"
  # Wait for the actual worker even when an early result already matches.
  cat >> "$tmp/Host.swift" <<'SWIFT'
extension ClipboardStore {
  var fixtureWorker: Task<Void, Never>? { recognition }
  var fixtureAccurateReady: Bool { accurateReady }
}
SWIFT
  swiftc -j 2 -parse-as-library -module-cache-path "${CLIPBOARD_MODULE_CACHE:-$tmp/modules}" \
    "$tmp/Host.swift" "$tmp/Notifications.swift" "$tests/DiscoverClipboardLifecycleTests.swift" \
    -o "$tmp/lifecycle"
  "$tmp/lifecycle" exercise "$(uuidgen)"
  token=$(uuidgen)
  "$tmp/lifecycle" quit "$token" | grep -F 'PASS AppKit reached termination'
  "$tmp/lifecycle" relaunch "$token"
fi
