#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-pictures.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - > "$scratch/Checks.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/QuickTools/"
def members(file, *names):
    path = base + file + ".swift"
    return "".join(declaration(path, "    " + name) for name in names)

def extend(host, file, *names):
    print("extension " + host + " {")
    print(members(file, *names))
    print("}")

print(Path("Tests/OrbitPictures/Fixtures.swift").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
extend("ScreenshotSupport", "ScreenshotSupport", "static func isRecentCaptureCacheFileName(",
       "enum BackdropID:", "struct BackdropStyle:", "enum BlurStyleID:",
       "struct PickableWindow:", "static func window(at")
extend("ScreenshotRenderer", "ScreenshotRenderer", "enum BackdropFill ")
print(declaration("Tests/ScreenshotCountdownTests.swift", "    final class Clock"))
print(declaration("Tests/ScreenshotCountdownTests.swift", "    class ChooserState"))
print("final class ScreenCaptureService: ChooserState {")
print(members("ScreenCaptureService", "func performAfterDelay(", "private func tickCountdown(",
              "func cancelCountdownIfActive()").replace("DispatchQueue.main.asyncAfter", "Clock.main.asyncAfter"))
print("}")
editor = "ScreenshotEditorController"
print("extension Editor {")
print(members(editor, "var backdropFill:", "private func applyBlurToSelection()"))
print("}")
extend("Preview", "ScreenshotQuickPreviewController", "enum Action ", "private func pauseAutoDismiss(",
       "private func finishAction(", "private func perform(", "private func performSystemShare(")
extend("Overlay", "ScreenshotSelectionController", "func refreshPointerState(", "private func updatePointerHover(")
extend("Scroll", "ScreenshotScrollingCapture", "enum Result ", "private enum CompletedResult ",
       "private static func completed(", "private static func stitch(")
print(Path("Tests/OrbitPictures/Checks.swift").read_text()
      .replace("// TOOL", members(editor, "@Published var tool:"))
      .replace("// CAPTURE", declaration(base + "ScreenshotCaptureEngine.swift", "        func independentCapture(")))
PY

swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target "$(uname -m)-apple-macosx14.0" \
    Sources/YQUtilities/Services/QuickTools/RecentCaptureStore.swift \
    Tests/OrbitPicturesRegressionTests.swift "$scratch/Checks.swift" -o "$scratch/check"
"$scratch/check"
