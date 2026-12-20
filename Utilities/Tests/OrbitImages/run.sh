#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-images.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# Extract real pin key dispatch and the bitmap drawing pass. No window,
# pasteboard, monitor, live input or screen capture is needed.
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

base = Path('Sources/YQUtilities/Services/QuickTools')
pin = base / 'ScreenshotPinController.swift'
selection = base / 'ScreenshotSelectionController.swift'
support = base / 'ScreenshotSupport.swift'
def constants():
    lines = support.read_text().splitlines(True)
    return ''.join(line for line in lines if line.startswith('    static let captureLoupe'))
helpers = constants() + ''.join(declaration(str(support), '    static ' + prefix) for prefix in [
    'var captureLoupeMaxZoom:', 'func imagePixelPoint(', 'func captureLoupeSampleSide(',
    'func cropLoupeSampleRect(', 'func captureLoupeGridVisible(', 'func captureLoupeTargetPixelRect('])
drawing = ''.join(declaration(str(selection), '    private ' + prefix) for prefix in [
    'func drawCaptureLoupe(', 'func drawLoupeGrid(', 'func captureLoupeFrame(', 'static func reticle('])
source = Path('Tests/OrbitImages/Fixtures.swift').read_text()
source = source.replace('// @suite', declaration('Tests/TestSuite.swift', 'final class TestSuite'))
source = source.replace('// @support', helpers).replace('// @drawing', drawing)
source = source.replace('// @keyboard', declaration(str(pin), '    override func keyDown('))
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" -target arm64-apple-macosx14.0 \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
