#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 2026-12-20. Run camera lifecycle checks without AVFoundation.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-camera.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration
base = "Sources/YQUtilities/Services/QuickTools/CameraPreview"
body = declaration(base+"Service.swift", "final class CameraPreviewService:")
body = body.split("    // MARK: - Panel")[0] + "}\n"
body = body.replace("NotificationCenter.default", "cameraEvents").replace("DispatchQueue", "FixtureQueue")
Path(sys.argv[1]).write_text("import Foundation\nimport os\nimport Combine\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(base+"Support.swift", "final class CameraPreviewRequest:")
    + body + Path("Tests/OrbitMicrophone/Camera.swift").read_text())
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
