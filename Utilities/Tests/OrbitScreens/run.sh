#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-screens.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-${CLANG_MODULE_CACHE_PATH:-$scratch/cache}}"

python3 -B - "$scratch" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
import generate_sources as gen
from generate_sources import declaration

scratch = Path(sys.argv[1])
gen.OUTPUT = scratch
gen.main()
base = "Sources/YQUtilities/Services/"
brightness = base + "Display/BrightnessService.swift"
capture = base + "Display/ExtraBrightnessService.swift"
windows = base + "WindowLayout/WindowLayoutService.swift"
gesture = base + "WindowLayout/WindowGestureSupport.swift"
layout = base + "WindowLayout/WindowLayoutSupport.swift"
source = Path("Tests/OrbitScreens/Fixture.swift.in").read_text()
source += declaration("Tests/TestSuite.swift", "final class TestSuite")
source += declaration(brightness, "private final class KeyboardLightBridge")
source += declaration(layout, "enum WindowLayoutAction:").split("    static let shortcutActions:")[0] + "}\n#sourceLocation()\n"
source += declaration(gesture, "enum WindowEdgeSnapZone:")
# Leave out the two UI-only methods that require localisation and preview geometry.
for kind, method in [("enum WindowEdgeSnapPlacementGroup:", "    func title("),
                     ("struct WindowEdgeSnapLayout:", "    static func previewRect(")]:
    part = declaration(gesture, kind)
    start = part.index(method)
    source += part[:start] + part[part.index("\n    }", start) + 6:]
for host, path, members in [
    ("Keys", brightness, ["func setKeyboardLightLevel(", "private func commitKeyboardLightLevel(",
                          "func refreshKeyboardLight(", "private func scheduleKeyboardLightNotice(",
                          "private var keyboardNoticesAllowed:", "private func deliverKeyboardLightNotice(",
                          "private func syncKeyTap("]),
    ("Audio", brightness, ["private struct AudioRoute {", "private func confirmSliderWrite(",
                           "private static func defaultOutputDevice("]),
    ("Capture", capture, ["private func checkNativeCapture(", "@MainActor private func finishNativeCaptureCheck("]),
    ("Windows", windows, ["private func edgeSnapWindowIsEligible(", "private func flushPending("]),
]:
    source += "extension " + host + " {\n"
    for member in members:
        source += declaration(path, "    " + member)
    source += "}\n"
(scratch / "main.swift").write_text(source)
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$services"/Display/{BrightnessSupport,MonitorVolumeKeySettings}.swift \
    "$services"/{KeepAwakeAutomationSupport,SessionActivitySupport}.swift \
    Tests/DisplayRestorationTests.swift "$scratch/DisplayRestoration.swift" \
    Tests/OrbitScreensRegressionTests.swift "$scratch/main.swift" -o "$scratch/screens"

# Fail closed if a framework import takes precedence over a device test double.
nm -u "$scratch/screens" > "$scratch/imports"
if grep -E '_(CGDisplayIs(Active|Asleep)|CGEvent(SourceButtonState|Post)|AudioObjectGetPropertyData|AXIsProcessTrusted)$' "$scratch/imports"; then
    echo "A test double resolved to a system function" >&2
    exit 1
fi
"$scratch/screens"
