#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-startup.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# Compile just the feature transitions and title composition. Neither the
# controller nor a service is constructed against the real application.
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration
app = "Sources/YQUtilities/App/"
status = app + "StatusItemController.swift"
runtime = app + "FeatureRuntime.swift"
renderer = app + "MenuBarRenderer.swift"
source = Path("Tests/OrbitStartup/Fixture.swift").read_text()
groups = ["struct MetricStatusGroup", "private struct CombinedMetricHitRun", "static func metricStatusGroups(",
          "private static func countdown(", "private static func appendMetrics("]
transitions = ["private func mayFlip(", "func setAvailable(", "func replaceAvailable(",
               "private func update(", "func sync("]
def methods(path, names):
    return "".join(declaration(path, "    " + name) for name in names)
cases = "".join(line for line in declaration(renderer, "enum MenuBarMetric:").splitlines(True)
                if line.startswith("    case "))
source = source.replace("// METRICS", cases).replace("// GROUPS", methods(status, groups))
source = source.replace("// TRANSITIONS", methods(runtime, transitions))
Path(sys.argv[1]).write_text("import Foundation\n" + declaration("Tests/TestSuite.swift", "final class TestSuite") + source)
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
