#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-paste.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/"
history = "Clipboard/ClipboardHistoryService"
def extend(host, source, *prefixes):
    print("extension " + host + " {")
    for prefix in prefixes:
        print(declaration(root + source + ".swift", "    " + prefix))
    print("}")

for path in sorted(Path("Tests/OrbitPaste").glob("*.swift")):
    print(path.read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(root + history + ".swift", "enum ClipboardHistoryMoveDirection"))
extend("History", history, "private func moveDestination(", "private func writeToPasteboard(",
       "private func finishHistoryWrite(", "private static func copiedPNGImage(")
extend("Panel", history, "private func installDismissMonitors(", "private static func isDismissClick(",
       "private static func window(", "private func removeDismissMonitors(", "func hideHistoryWindow(")
extend("Panel", "Clipboard/ClipboardIgnoredApps", "func setHistoryRunning(",
       "private func startTrackingActivations(", "private static func frontmostBundleID(")
extend("Images", history, "enum ThumbnailSource:", "private static func key(for source:",
       "static func imageDimensions(", "static func cleanup(")
extend("Finder", "Finder/FinderCutPaste", "private enum MoveOutcome", "private static func move(_ src:",
       "private static func uniqueDestination(")
extend("Finder", "Finder/FinderNewFileService", "private static func handle(_ request:",
       "private static func requestedItem(")
extend("Toolbar", "Finder/FinderNewFileToolbarRecovery", "static func restore(completion:")
extend("Organizer", "ManagedDownloads/WhatsAppDownloadOrganizer", "func setDestination(",
       "private static func destinationSetting(")
print("enum TextSnippetSupport {}")
extend("TextSnippetSupport", "Snippets/TextSnippetSupport", "private static func normalizedTimeZoneText(",
       "static func matchingTimeZoneIdentifiers(", "static func resolvedTimeZoneIdentifier(")
print(Path("Tests/OrbitPasteRegressionTests.swift").read_text())
print("""
let suite = TestSuite()
let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
OrbitPasteRegressionTests.run(suite)
let history = History(), panel = Panel()
history.check(suite)
panel.check(suite)
try Images.check(suite, scratch)
try Finder.check(suite, scratch)
Toolbar.check(suite, scratch)
Organizer().check(suite, scratch)
suite.finish()
""")
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" "$scratch/main.swift" \
    Sources/YQUtilities/Core/FinderNewFileSupport.swift "$services/Finder/FinderTransfer.swift" \
    "$services/Clipboard/ClipboardHistoryWrite.swift" "$services/Clipboard/HistoryDestination.swift" \
    -o "$scratch/check"
"$scratch/check" "$scratch"
