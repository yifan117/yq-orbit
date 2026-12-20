#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-preferences.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
cache="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$cache"

# Only Foundation and local doubles are available to the selected methods.
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration
core = "Sources/YQUtilities/Core/"
permissions = core + "Permissions.swift"
monitor = core + "SecureInputMonitor.swift"
fixture = Path("Tests/OrbitPreferences/Fixture.swift").read_text()
requests = "".join(declaration(permissions, "    func " + method + "(")
                   for method in ("requestAccessibility", "requestScreenRecording"))
requests += declaration(permissions, "    private func requestActivePermission(")
polling = "".join(declaration(monitor, prefix) for prefix in (
    "    func setObservingSurface(", "    func setSettingsWindowOpen(",
    "    private func reconcile(", "    private static func sessionHolder("))
Path(sys.argv[1]).write_text(
    "import Foundation\n" + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + fixture.replace("// REQUESTS", requests).replace("// POLLING", polling))
PY
swiftc -j 1 -module-cache-path "$cache" Sources/YQUtilities/Core/SecureInputSupport.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
