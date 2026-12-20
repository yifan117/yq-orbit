#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-focus.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
services = root + "Services/"
activator = services + "Switcher/WindowActivator.swift"
dock = services + "DockPreview/DockPreviewSupport.swift"
focus = services + "FocusFollowsMouse/FocusFollowsMouse"
layout = services + "WindowLayout/WindowLayoutSupport.swift"
gesture = services + "WindowLayout/WindowGestureSupport.swift"
controls = root + "UI/WindowGestureControls.swift"

model = declaration("Tests/TestSuite.swift", "final class TestSuite")
model += declaration(dock, "enum DockPreviewFrameSupport {")
model += "enum DockPreviewSupport {\n" + declaration(dock, "    static func constrain(").replace(" = edgePadding", "") + "}\n"
model += "enum SwitcherSupport {\n" + declaration(services + "Switcher/SwitcherSupport.swift",
    "    static func shouldRestoreSourceAfterTargetMinimizeIntent(") + "}\n"
model += "enum FocusFollowsMouseSupport {\n" + "".join(declaration(focus + "Support.swift", prefix)
    for prefix in ["    static func focusedWindowIsDesktop(", "    static func desktopKeepsFocus("]) + "}\n"
action = declaration(layout, "enum WindowLayoutAction:")
assert action.count("    var shortcutID:") == 1
model += action.split("    var shortcutID:")[0] + "}\n#sourceLocation()\n"
model += declaration(layout, "enum WindowLayoutTargetCapability:")
model += "".join(declaration(gesture, prefix) for prefix in [
    "enum WindowEdgeSnapZone:", "enum WindowEdgeSnapPlacementGroup:", "struct WindowEdgeSnapLayout:"])
model += declaration(controls, "private enum WindowEdgeSnapMenuEntry {")
host = Path("Tests/OrbitFocus/Fixtures.swift").read_text()
for marker, body in [
    ("model", model),
    ("activation", "".join(declaration(activator, prefix) for prefix in [
        "    static func setWindowMinimized(", "    static func restoreFrameAfterDockHold(",
        "    fileprivate static func restoreSourceAfterTargetMinimizeIntent("])),
    ("desktop", declaration(focus + "Service.swift", "        func verify(afterLoss:")),
    ("menu", declaration(controls, "    private func menu(for zone:"))]:
    token = "// Insert " + marker
    assert host.count(token) == 1
    host = host.replace(token, body)
Path(sys.argv[1]).write_text(host)
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" -target arm64-apple-macosx14.0 "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
