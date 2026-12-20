#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-airplay.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CFFIXED_USER_HOME="$scratch"

# Compile just the two clocks and their existing contract checks. No renderer or device.
python3 -B - > "$scratch/main.swift" <<'PY'
import runpy
declaration = runpy.run_path("Tests/generate_sources.py")["declaration"]
air = "Sources/YQUtilities/Services/Audio/AirPlayRouteManager.swift"
print("import Foundation")
print(declaration("Tests/TestSuite.swift", "final class TestSuite "))
for prefix in ("enum AirPlayAvailability ", "struct AirPlayIdleTimer ", "struct AirPlayRendererWatch "):
    print(declaration(air, prefix))
print("enum ClockTests {")
for name in ("countdown", "resuming", "pausing", "rendererWatch"):
    print(declaration("Tests/AirPlayStreamTests.swift", "    private static func " + name + "(")
          .replace("private static func", "static func", 1))
print("}\nlet suite = TestSuite()")
print("ClockTests.countdown(suite); ClockTests.resuming(suite); ClockTests.pausing(suite); ClockTests.rendererWatch(suite)")
print("OrbitAirplayRegressionTests.run(suite)\nsuite.finish()")
PY
swiftc -j 1 -swift-version 5 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Tests/OrbitAirplayRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
