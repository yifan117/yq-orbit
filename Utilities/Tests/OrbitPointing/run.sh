#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 2026-12-20. Exercise menu traversal and recovery with isolated fixtures.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-pointing.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/Methods.swift" <<'PY'
from pathlib import Path
from runpy import run_path
import sys

declaration = run_path("Tests/generate_sources.py")["declaration"]
root = "Sources/YQUtilities/Services/"
menu = root + "MouseNavigation/MouseNavigationService.swift"
recovery = root + "MouseAcceleration/MouseAccelerationRecovery.swift"
Path(sys.argv[1]).write_text(
    "import Foundation\nextension MenuFixture {\n"
    + declaration(menu, "    private struct MenuSearch {").replace("private struct", "struct", 1)
    + declaration(menu, "    private func findMenuItems(").replace("private func", "func", 1)
    + "}\nextension RecoveryFixture {\n"
    + declaration(recovery, "    static func restorePending(using")
    + declaration(recovery, "    private static func service(for")
    + "}\n"
)
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/MouseNavigation/MouseNavigationSupport.swift \
    Sources/YQUtilities/Services/MouseAcceleration/MouseAccelerationSupport.swift \
    Tests/OrbitPointing/Fixtures.swift "$scratch/Methods.swift" -o "$scratch/check"
"$scratch/check"
