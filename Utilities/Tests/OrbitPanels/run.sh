#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-panels.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# Run the actual view algorithms without a window server or SwiftUI host.
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration
ui = "Sources/YQUtilities/UI/"
resize = declaration(ui + "Scratchpad/ScratchpadView.swift", "    final class ResizeBorderOverlayView:")
flow = declaration(ui + "QuickLauncher/QuickLauncherView.swift", "struct FlowLayoutLite:")
limit = declaration(ui + "Feedback/FeedbackView.swift", "    private static func limit(")
Path(sys.argv[1]).write_text(resize + flow + "enum Feedback {\n" + limit.replace("private static", "static", 1)
                           + "}\n" + Path("Tests/OrbitPanels/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
