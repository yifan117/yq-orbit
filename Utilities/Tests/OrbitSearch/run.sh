#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/orbit-search.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp/" HOME="$tmp" CFFIXED_USER_HOME="$tmp"
src=Sources/YQUtilities/Services/CommandBar
python3 -B - "$tmp/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = Path("Sources/YQUtilities")
bar = base / "Services/CommandBar"
tests = Path("Tests/OrbitSearch")
catalog = bar / "CommandBarCatalog.swift"
service = bar / "CommandBarService.swift"
view = base / "UI/CommandBar/CommandBarView.swift"

def members(path, *names):
    return "".join(declaration(str(path), "    " + name) for name in names).replace("    private ", "    ")

Path(sys.argv[1]).write_text(
    (tests / "Fixture.swift").read_text()
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(str(catalog), "struct CommandBarEntry:")
    + "enum SystemShortcutTakeoverSupport {\n"
    + members(base / "Services/SystemShortcutTakeoverSupport.swift", "static func emojiShortcutMayArm(")
    + "}\nextension Volume {\n" + members(catalog, "static func readBootVolumeSpace(")
    + "}\nextension CommandBarCatalog {\n"
    + members(catalog, "static func uninstallSelectionEntries(", "private static func applyBrightness(")
    + "}\nextension CommandBarService {\n"
    + members(service, "struct RowAction:", "func syncEmojiShortcut(", "func completeSelection(",
              "private func scheduleAnswerRefresh(", "private func rebuildRunningEntries(",
              "private func skinToneActions(", "private func recordUsage(", "private func restart(",
              "private func observeRestartTermination(", "private func cancelPendingRestart(",
              "private func rememberPasteTarget(", "private func frontmostPasteTarget(")
    + "}\nextension Titles {\n"
    + members(view, "private func titleView(", "private func highlighted(")
        .replace("    func titleView(", "    @ViewBuilder func titleView(")
    + "}\n" + (tests / "Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$tmp/modules}" "$tmp/main.swift" \
    Tests/OrbitSearchRegressionTests.swift "$src"/CommandBar{Emoji,Support,Preferences,Links,QueryMemory}.swift \
    -o "$tmp/check"
"$tmp/check"
