#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-mixer.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
python3 -B - > "$scratch/main.swift" <<'PY'
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

print("import Foundation")
print('enum AppFeature { case mixer, audioPriority, soundOutputSwitcher }')
print('enum AirPlayRouteManager { static let airPlaySentinelUID = "airplay" }')
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("let suite = TestSuite()")
print("OrbitMixerRegressionTests.run(suite)")
print("suite.finish()")
PY
swiftc -j 1 -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/Audio/MixerRoutingSupport.swift \
    Tests/OrbitMixerRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
