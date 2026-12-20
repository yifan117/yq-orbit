#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-selection.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/Extracted.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/"
quick = base + "QuickTools/"
radial = base + "RadialMenu/"
models = radial + "RadialMenuSupport.swift"
tap = radial + "RadialMenuService.swift"
sharing = quick + "ScreenshotShareService.swift"

# Keep the model declarations and their stored defaults without UI helpers.
def model(prefix, stop):
    body, marker, _ = declaration(models, prefix).partition(stop)
    assert marker, prefix
    return body + "}\n#sourceLocation()\n"

buttons = Path(base + "MouseButtons/MouseButtonShortcutSupport.swift").read_text().splitlines(True)
constants = "".join(line for line in buttons if line.startswith((
    "    static let buttonRange:", "    static let backButtonNumber:", "    static let forwardButtonNumber:"
)))
source = (
    "import Foundation\nimport CoreGraphics\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + "enum ScreenshotSupport {\n"
    + declaration(quick + "ScreenshotSupport.swift", "    enum BackdropID:")
    + declaration(quick + "ScreenshotSupport.swift", "    struct BackdropStyle:")
    + "}\n"
    + model("enum RadialMenuColor:", "    func color(")
    + model("struct RadialMenuProfile:", "    func displayName(")
    + model("struct RadialMenuItem:", "    var tool:")
    + "enum MouseButtonShortcutSupport {\n" + constants + "}\n"
    + declaration(models, "enum RadialMenuMouseTrigger:")
    + declaration(models, "extension RadialMenuProfile {")
    + declaration(models, "extension RadialMenuItem {")
    + declaration(models, "private struct FailableRadialMenuItem:")
    + declaration(quick + "ScreenshotSharingSupport.swift", "struct ScreenshotShareRecord:")
    + declaration(sharing, "enum ScreenshotShareError:")
    + "extension Storage {\n" + declaration(sharing, "    private func loadRecords(") + "}\n"
    + "extension Capture {\n"
    + declaration(quick + "ScreenshotCaptureEngine.swift", "    private static func accessibilityAttachedWindowIDs(")
    + "}\n"
    + "extension RadialMenuService {\n"
    + declaration(tap, "    private func syncMouseTap(")
    + declaration(tap, "    private func tearDownMouseTap(")
    + "}\n"
)
# The driver invokes the private methods from extensions in the same file.
Path(sys.argv[1]).write_text(source + Path("Tests/OrbitSelection/Fixtures.swift").read_text())
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target arm64-apple-macosx14.0 \
    Sources/YQUtilities/Services/SessionActivitySupport.swift Tests/OrbitSelectionRegressionTests.swift \
    "$scratch/Extracted.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
