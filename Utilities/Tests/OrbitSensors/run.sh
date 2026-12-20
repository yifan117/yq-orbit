#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-sensors.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/cache}"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

disk = "Sources/YQUtilities/Services/Metrics/DiskSampler.swift"
source = Path("Tests/OrbitSensors/Activity.swift.in").read_text()
source += declaration("Tests/TestSuite.swift", "final class TestSuite {")
source += 'enum DefaultsKey { static let menuBarDiskStyle = "menuBarDiskStyle", networkSpeedUnit = "networkSpeedUnit" }\n'
# Reuse the in-memory mount fixture without compiling notification delivery.
fixture = Path("Tests/DiskCapacityTests.swift").read_text()
source += fixture[:fixture.index("    final class Delivery")] + "}\n"
common = ["private struct DiskMetadata {", "private struct MountedVolume {", "func sample(",
          "private static func bestCounter(", "private func sortVolumes("]
def methods(prefixes):
    return "".join(declaration(disk, "    " + prefix).replace("    private ", "    ", 1)
                   for prefix in prefixes)
source += "extension DiskCapacityTests { final class Sampler: Fixture {\n"
source += methods(common + ["private func metadata(", "private static func mountedVolumes(",
                            "private static func importantFree(", "private static func positiveUInt(_ value: Int?)",
                            "private static func positiveUInt(_ value: Int64?)"])
source += "} }\nextension ActivityProbe {\n" + methods(common) + "}\n"
source += """
let suite = TestSuite()
OrbitSensorsRegressionTests.run(suite)
ActivityProbe().check(suite)
suite.finish()
"""
Path(sys.argv[1]).write_text(source)
PY

swiftc -swift-version 5 -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/Metrics/{DiskSupport,MetricFormat}.swift \
    Tests/OrbitSensorsRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
