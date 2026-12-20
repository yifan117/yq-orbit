#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-snapshots.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/Extracted.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/"
def source(file, *prefixes):
    path = base + "QuickTools/Screenshot" + file + ".swift"
    return "".join(declaration(path, prefix) for prefix in prefixes)

def extend(name, file, *members):
    return "extension " + name + " {\n" + source(file, *("    " + s for s in members)) + "}\n"

fixtures = Path("Tests/OrbitSnapshots/Fixtures.swift").read_text()
Path(sys.argv[1]).write_text(fixtures + "\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + source("SharingSupport", "struct ScreenshotShareRecord:")
    + source("ShareService", "enum ScreenshotShareError:")
    + "enum RecorderTextOverlay {\n"
    + declaration(base + "Recorder/RecorderTextOverlay.swift", "    enum Anchor:") + "}\n"
    + extend("ScreenshotSupport", "Support", "enum BackdropID:", "struct BackdropStyle:",
             "static func removeTemporaryDragDirectories(", "enum ColorID:", "struct WatermarkStyle:",
             "struct WatermarkPlacement ", "static func watermarkPlacement(", "static func watermarkFontSize(",
             "static func watermarkImageWidth(")
    + extend("ScreenshotRenderer", "Renderer", "enum BackdropFill ", "private static func drawFill(",
             "private static func drawCoverImage(", "static func nsColor(", "private static func applyShadow(",
             "static func drawWatermark(")
    + extend("ScreenshotCapturePolicy", "CapturePolicy", "static func layerCoversFrame(")
    + extend("Engine", "CaptureEngine", "static func captureIndependentWindow(")
    + extend("ScreenshotShareService", "ShareService", "private func deleteRemote(", "private func deletionRequest(")
    + extend("Uploader", "Service", "private func shareDirect(")
    + extend("ScreenshotQuickPreviewController", "QuickPreviewController", "private func deleteSharedLink(",
             "@MainActor private func clearDeletedLink(", "fileprivate static func size(")
    + extend("Preview", "QuickPreviewController", "private var preview:", "private var thumbnail:",
             "private func previewHoverChanged(")
    + source("SelectionController", "private struct CaptureKeyHint:", "private struct CaptureChromeBackdrop")
    + extend("Guide", "SelectionController", "private var contextualGuide:", "private var guideHelp:",
             "private var guideHints:"))
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target "$(uname -m)-apple-macosx14.0" \
    Tests/OrbitSnapshotsRegressionTests.swift "$scratch/Extracted.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
