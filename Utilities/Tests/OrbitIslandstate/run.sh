#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-islandstate.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CFFIXED_USER_HOME="$scratch"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-${CLANG_MODULE_CACHE_PATH:-$scratch/cache}}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/"
notch = base + "Notch/NotchService.swift"
support = base + "Notch/NotchSupport.swift"
mascot = base + "Notch/NotchMascotSupport.swift"
clock = "Tests/NotchScreenRefreshTests.swift"
print("import AppKit")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(base + "Metrics/PowerSampler.swift", "struct PowerReading"))
print(declaration(base + "QuickTools/ScratchpadSupport.swift", "enum ScratchpadFocusedShortcut"))
for prefix in ["enum AgentProvider:", "struct AgentLimitWindow:", "enum AgentUsageEvent:"]:
    print(declaration(base + "AgentUsage/AgentUsageModels.swift", prefix))
for prefix in ["struct NotchActivityPickerLayout", "struct NotchSessionState"]:
    print(declaration(support, prefix))
print(Path(mascot).read_text().split("enum NotchMascotSupport {")[0])
print("extension NotchMascotSupport {")
print(declaration(mascot, "    static func powerReaction("))
print("}")
print("enum Clock {")
for prefix in ["struct Deadline", "final class Scheduler", "final class Timer", "enum RunLoop"]:
    print(declaration(clock, "    " + prefix))
print("    enum DispatchQueue { static var main = Scheduler() }\n}")
for prefix in ["final class NSScreen:", "enum SpaceWindowBridge", "enum NotchAppFullscreen"]:
    print(declaration("Tests/NotchMirrorTests.swift", "    " + prefix))
for prefix in ["enum AppFeature", "final class BrightnessService"]:
    print(declaration("Tests/NotchFullscreenTests.swift", "    " + prefix))
print(Path("Tests/OrbitIslandstate/Fixture.swift").read_text())
print("extension Island {")
print(declaration("Tests/NotchScreenEdgeClickTests.swift", "    final class NSEvent {")
      .replace("    final class NSEvent {", "    final class NSEvent {\n        var charactersIgnoringModifiers: String?"))
print("}")
print("extension Island.NSEvent { static var mouseLocation: CGPoint { CGPoint(x: -520.25, y: 0) } }")
print("extension Island {")
for prefix in [
    "var compactActivityPickerLayout:", "private var capsuleSurfaceSize:", "private func holdNotification(",
    "private func handleScratchpadKey(", "private func stepBack(", "func scheduleCaptureControlsCollapse(",
    "private func compactMusicTransition(", "private func syncHiddenHoverMonitoring(", "private func bringIsland(",
    "private func syncScreenEdgeClicks(", "private func syncHostedStatusMonitoring(", "private var needsHostedStatusItems:",
    "private func stopHostedStatusMonitoring(", "private func readStatusItemOverlap(",
    "private func updateFullscreenVisibility(", "private func installObservers(", "private func observeSessionChanges(",
    "private func showAgentEvent(", "private func powerChanged(", "private func beginMascotVisit(",
]:
    print(declaration(notch, "    " + prefix))
print("}")

# Use the same click and volume fixture interfaces as the combined suite.
print(declaration("Tests/NotchClickElsewhereTests.swift", "enum NotchClickElsewhereTests"))
print("extension NotchClickElsewhereTests { final class Service: State {")
print(declaration(notch, "    private func clickedElsewhere(").replace("private func", "func", 1))
print("}\nfinal class Preview: PreviewState {")
print(declaration(base + "QuickTools/ScreenshotQuickPreviewController.swift",
                  "    private func dismissForClickElsewhere(").replace("private func", "func", 1))
print("} }")
print("extension NotchVolumeFeedbackTests { final class Service: Island {")
print(declaration(notch, "    func showVolume("))
print("} }")
print(Path("Tests/OrbitIslandstateRegressionTests.swift").read_text())
print(Path("Tests/OrbitIslandstate/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
