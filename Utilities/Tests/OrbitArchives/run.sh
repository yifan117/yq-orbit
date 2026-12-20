#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ Software Solutions modification 2026-12-20 — Run the weekly renewal checks without the app.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-archives.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

Path(sys.argv[1]).write_text("import Foundation\n" + declaration("Tests/TestSuite.swift", "final class TestSuite") + """
enum DefaultsKey { static let notchAgentsClaudeProfile = "fixture" }
let suite = TestSuite()
OrbitArchivesRegressionTests.run(suite)
suite.finish()
""")
PY
src=Sources/YQUtilities/Services/AgentUsage
swiftc -swift-version 5 -j 1 -whole-module-optimization -Onone -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    "$src"/{AgentUsageModels,AgentUsageSummary,AgentPricing,ClaudeAccountProfile,AgentClaudeAppUsage}.swift \
    Tests/OrbitArchivesRegressionTests.swift "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks"
