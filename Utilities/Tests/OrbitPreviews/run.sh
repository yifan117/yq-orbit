#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-previews.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/DockClick/DockClick"
service, support = base + "Service.swift", base + "Support.swift"
def constant(path, name):
    line, = (s for s in Path(path).read_text().splitlines() if "static let " + name + ":" in s)
    return line + "\n"

fixture = Path("Tests/OrbitPreviews/Fixtures.swift.in").read_text()
policy = constant(support, "dragSlop") + declaration(support, "    static func isDragMovement(")
handlers = constant(service, "syntheticEventMarker") + "".join(declaration(service, prefix) for prefix in (
    "    private func handleDragged(", "    private static func replayPress(", "    private func handleUp("))
source = fixture.replace("// Policy", policy).replace("// Handlers", handlers)
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -swift-version 5 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
