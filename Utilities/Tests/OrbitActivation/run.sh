#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-activation.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

folder = Path("Tests/OrbitActivation")
source = "\n".join((folder / (name + ".swift.inc")).read_text()
                   for name in ("Focus", "Switcher", "SourceHistory", "Inventory"))
def inject(marker, file, *prefixes):
    global source
    path = "Sources/YQUtilities/Services/" + file + ".swift"
    if file.startswith("Tests/"):
        path = file + ".swift"
    assert source.count("// " + marker + "\n") == 1
    source = source.replace("// " + marker + "\n", "".join(declaration(path, p) for p in prefixes))

inject("QUEUE", "Tests/SwitcherActivationTests", "    final class DeferredQueue")
inject("HISTORY", "Tests/SwitcherQuickCommitTests", "    final class HistoryFixture")
inject("CONFIRM", "Switcher/WindowUseTracker", "    func confirmSwitchSource(")
inject("SUPPORT_TYPES", "Switcher/SwitcherSupport", "struct SwitcherActivationPlan:", "enum SwitcherAppActivationRoute:")
inject("SUPPORT", "Switcher/SwitcherSupport", *["    static func " + p + "(" for p in (
    "usesActivationClick", "isCompatibilityLayerApp", "activationPlan", "appActivationRoute",
    "shouldKeepMinimizeRestoreObserver")])
inject("BRIDGE", "Switcher/SpaceWindowBridge", "    private enum FocusAttempt", "    static func frontWindow(",
       "    private static func makeKeyWithPress(", "    private static func postKeyPress(",
       "    private static func postFocusRecord(")
inject("ACTIVATE", "Switcher/WindowActivator", "    private static func activateApp(", "    static func focusAfterSpaceHop(")
inject("OBSERVE", "Switcher/WindowActivator", "    private func handleAppActivation(")
inject("READ", "Switcher/WindowActivator", "    private enum FocusedWindowOutcome", "    private struct FocusedWindowReading",
       "    private static func focusedWindowReading(")
inject("ERROR", "Switcher/WindowEnumerator", "        func error(for attribute:")
inject("SWITCHER", "Switcher/AppSwitcher", *["    private func " + p + "(" for p in (
    "runEventTap", "finishEventTapThread", "resumePendingCommitAfterClose", "refreshSessionPreviews")])
inject("CAPTURE", "Switcher/WindowPreviewProvider", "    static func captureViaWindowServer(")
inject("PANEL", "DockPreview/DockPreviewService", "    private func refreshMissingPreviews(")
inject("TILES", "DockTileResolver", "    private struct TileList", "    private static func tiles(")
inject("INVENTORY", "Switcher/SwitcherWindowInventory", "    private func finishDiscoveries(", "    private func flushFocusBurst(")
Path(sys.argv[1]).write_text(declaration("Tests/TestSuite.swift", "final class TestSuite") + source)
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    Sources/YQUtilities/Services/Switcher/{WindowUseOrder,SwitcherFocusBurst}.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
