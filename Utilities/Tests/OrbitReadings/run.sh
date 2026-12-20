#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-readings.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" CFFIXED_USER_HOME="$scratch" HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
disk = services + "Metrics/DiskSupport.swift"
alerts = services + "SystemMonitor/MonitorAlertService.swift"
Path(sys.argv[1]).write_text(
    "import Foundation\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(disk, "struct DiskSMARTReading:")
    + declaration(disk, "struct DiskDeviceReading:")
    + declaration(disk, "struct DiskReading:")
    + declaration(alerts, "struct DiskAlertGate")
    + """
let suite = TestSuite()
OrbitReadingsRegressionTests.run(suite)
suite.finish()
""")
PY
swiftc -j 1 -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" \
    Tests/OrbitReadingsRegressionTests.swift -o "$scratch/check"
"$scratch/check"
