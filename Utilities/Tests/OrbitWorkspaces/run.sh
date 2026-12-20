#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-workspaces.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/"
folder = Path("Tests/OrbitWorkspaces")
source = "\n".join(path.read_text() for path in sorted(folder.glob("*.swift.inc")))

def inject(marker, name, *prefixes, scope=None):
    global source
    path = (name if name.startswith("Tests/") else root + name) + ".swift"
    token = "// " + marker + "\n"
    assert source.count(token) == 1, marker
    body = "".join(declaration(path, p, scope=scope) for p in prefixes)
    source = source.replace(token, body)

bridge = "Switcher/SpaceWindowBridge"
activator = "Switcher/WindowActivator"
inject("Screens", "Tests/PointerDisplayLookupTests", "    final class Screen {", "    enum Bridge {")
inject("Display", bridge, "    struct Topology {", "    static func visibleSpace(near")
inject("IDs", bridge, "    static func allWindowIDs()", "    private static func windowTags(of")
inject("Query", "Tests/SwitcherFullscreenScopeTests", "        struct WindowQuery {")
inject("History", "Switcher/SwitcherWindowInventory", "    final class GroupedSource {")
inject("Titles", "Switcher/SwitcherWindowTitles", "    func refreshUnobserved(")
inject("Watcher", "Switcher/WindowUseTracker", "    private func runWatcher()", "    private func finishWatcher(")
inject("Queue", "Tests/SwitcherActivationTests", "    final class DeferredQueue {")
inject("Detach", activator, "    func invalidate()", "    private func detachObservers(",
       scope="fileprivate final class SwitcherWindowMinimizeRestore")
inject("Activate", activator, "    private static func activateSource(")
inject("Arrival", "Switcher/SpaceHop", "    private func focusOnArrival()")
inject("Pulses", "Switcher/SpaceHopSupport", "    static func arrivalPulseShouldFocus(")
inject("DockSupport", "DockPreview/DockPreviewSupport", "    static func adjacentWindowID(",
       "    static func prefetchDelay(")
inject("Dock", "DockPreview/DockPreviewService", "    private func selectAdjacentWindow(",
       "    private func currentZone(", "    private func schedulePrefetch(", scope="final class DockPreviewService:")
inject("Zone", "DockPreview/DockPreviewService", "private enum Zone {")
inject("Session", "SessionActivitySupport", "    static func tapShouldRun(")
inject("Navigation", "Switcher/SwitcherSupport", "    static func hoverMovesSelection(",
       "    static func gridSelectionIndex(", "    private static func clampedSelection(")
inject("Keys", "Switcher/AppSwitcher", "    static func launchTakeoverIDs(",
       "    private func setYieldsToExclusiveFullscreen(", "    func hoverSelect(index:",
       "    func select(index:", "    private func moveSelection(by")
Path(sys.argv[1]).write_text(declaration("Tests/TestSuite.swift", "final class TestSuite") + source)
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    Tests/OrbitWorkspacesRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
