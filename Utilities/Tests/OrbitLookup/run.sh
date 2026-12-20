#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-$PWD}/orbit-lookup.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp/" HOME="$tmp" CLANG_MODULE_CACHE_PATH="$tmp/modules"
src=Sources/YQUtilities
python3 -B - "$tmp/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = Path("Sources/YQUtilities")
bar = root / "Services/CommandBar"
tests = Path("Tests/OrbitLookup")

def members(path, *prefixes):
    return "".join(declaration(str(path), "    " + prefix) for prefix in prefixes)

catalog = bar / "CommandBarCatalog.swift"
service = bar / "CommandBarService.swift"
settings = root / "UI/Settings/CommandBarSettings.swift"
view = root / "UI/CommandBar/CommandBarView.swift"

# Keep private declarations in the same file as their checks.
Path(sys.argv[1]).write_text(
    (tests / "Fixture.swift").read_text()
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(str(catalog), "struct CommandBarEntry:")
    + "enum CommandBarSearch {\n"
    + members(bar / "CommandBarSupport.swift", "static func normalized(", "static func strippingInvisibles(",
              "private static func isInvisible(", "static func firstOccurrences(",
              "private static func unsignedValue(", "static func argumentValue(")
    + "}\nenum CommandBarRowShortcuts {\n"
    + members(bar / "CommandBarRowShortcuts.swift", "static func isUsable(", "static func takeOverKey(")
    + "}\nenum SystemShortcutTakeoverSupport {\n"
    + members(root / "Services/SystemShortcutTakeoverSupport.swift", "static func emojiShortcutMayArm(")
    + "}\nextension CommandBarCatalog {\n"
    + members(catalog, "static func quitEntries(", "private static func requestQuit(",
              "static func uninstallEntries(", "private static func runScript(",
              "static func answerEntry(", "private static func cleanClipboardURL(")
    + "}\nextension CommandBarService {\n"
    + members(service, "enum Mode:", "func setRowShortcut(", "private func handleCaptureKey(",
              "private func categoryHasContent(", "private func reloadFileSearchCaches(",
              "private func loadFileScopes(", "private func rebuildCatalog(",
              "private func runningApplication(", "func runSelected()", "private func submitUninstallReview(",
              "private func removeMonitors()")
    + "}\nextension Controls {\n"
    + members(settings, "private var emojiShortcutBinding:", "private func setEmojiShortcutEnabled(")
    + members(view, "private var uninstallHomebrewStatus:", "private func uninstallLabel(")
    + "}\n" + (tests / "Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$tmp/modules}" "$tmp/main.swift" \
    Tests/OrbitLookupRegressionTests.swift "$src/Core/ColorValue.swift" "$src/OrbitCore/LinkFilter.swift" \
    "$src"/Services/CommandBar/CommandBar{Calculator,Expressions,UnitCatalog,Colors,Dates,Preferences,Links,FileSearchSupport}.swift \
    -o "$tmp/check"
"$tmp/check"
