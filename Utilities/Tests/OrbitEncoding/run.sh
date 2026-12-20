#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Exercise recorder boundaries without real devices or preferences.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-encoding.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$scratch/cache}"
python3 -B - > "$scratch/Encoding.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

rec = "Sources/YQUtilities/Services/Recorder/Recorder"
editor = rec + "EditorController.swift"
fast = rec + "FastGIFWriter.swift"

def extend(target, source, *prefixes):
    print("extension " + target + " {")
    for prefix in prefixes:
        print(declaration(source, "    " + prefix))
    print("}")

print(Path("Tests/OrbitEncoding/Editor.swift.in").read_text())
render = Path("Tests/OrbitEncoding/Rendering.swift.in").read_text()
render = render.replace("// WRITER INIT", declaration(fast, "    init?(writer:"))
resource = "".join(declaration(fast, "        " + name) for name in
                   ("private init?()", "private static func pipelines(", "func makeTexture("))
assert resource.count("MTLCreateSystemDefaultDevice()") == 1
resource = resource.replace("MTLCreateSystemDefaultDevice()", "Self.fixtureDevice()")
print(render.replace("// RESOURCE INIT", resource))
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(rec + "Timeline.swift", "protocol RecorderTimelineBlock"))
print(declaration(rec + "TextOverlay.swift", "extension RecorderTimelineBlock"))
extend("ScreenshotSupport", "Sources/YQUtilities/Services/QuickTools/ScreenshotSupport.swift",
       "enum BlurStrength {", "enum BackdropID:", "struct BackdropStyle:")
extend("RecorderSupport", rec + "Support.swift", "static func unitPoint(", "static func filmstripTimes(")
extend("RecorderEditorModel", editor, "enum ExportPhase:", "private func loadThumbnails(",
       "private static func filmstrip(", "func applyPreset(", "private func persistEditPresets(",
       "func pickBlurArea(", "private func edit<Item:", "func export(_ output:", "private func finishExport(")
extend("RecorderExporter", rec + "Exporter.swift", "enum Output {", "enum Failure:")
print("extension RecorderExportActionFixture {")
print(declaration(editor, "    private func run(_ output:").replace("private func run", "func run", 1))
print("}")
extend("Plate", rec + "ComposerPlan.swift", "private static func backgroundPlate(",
       "private static func drawCardShadow(", "private static func drawFill(",
       "private static func drawGradient(", "private static func aspectFillRect(", "private static func loadImage(")
extend("RecorderGIFWriter", rec + "GIFWriter.swift", "private static func hasTransparency(")
extend("Fast", fast, "private func drain()", "private func checkCancellation()")

PY
swiftc -j 1 -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/Recorder/RecorderBlurRegion.swift \
    Tests/OrbitEncodingRegressionTests.swift "$scratch/Encoding.swift" -o "$scratch/check"
"$scratch/check"
