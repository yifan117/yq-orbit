#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-upgrades.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
python3 -B - > "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

print("import Foundation\nimport QuartzCore")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
for prefix in ("enum HomebrewPackageKind:", "struct HomebrewPackageUpdate:", "struct HomebrewCaskRecord:"):
    print(declaration("Sources/YQUtilities/Services/Homebrew/HomebrewSupport.swift", prefix))
print("enum NotchMotion {")
print(declaration("Sources/YQUtilities/Services/Notch/NotchSupport.swift", "    struct Spring: Equatable", scope="enum NotchMotion {"))
print("}")
controller = "Sources/YQUtilities/UI/CommandBar/CommandBarDroplet.swift"
body = "".join(declaration(controller, "    " + prefix) for prefix in (
    "func drop(", "func retract(", "private struct Flight {", "private static func area(", "private static func local("))
print(Path("Tests/OrbitUpgrades/Droplet.swift").read_text().replace("// insert controller", body))
print(declaration("Tests/CommandBarFeatureTests.swift", "enum CommandBarDropletContract {"))
print("""
enum DefaultsKey {
    static let appUpdatesRules = "rules", appUpdatesIncludeHomebrewApps = "brew"
    static let appUpdatesIncludeAppStore = "store", appUpdatesIncludeOnlineCatalog = "catalog"
}
enum AppUpdateFeedSupport { struct Feed: Hashable {} }
let suite = TestSuite()
OrbitUpgradesRegressionTests.run(suite)
CommandBarDroplet.check(suite)
CommandBarDropletContract.run(suite)
suite.finish()
""")
PY
swiftc -swift-version 5 -j 1 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/AppUpdates/AppUpdatesSupport.swift \
    Sources/YQUtilities/Services/CommandBar/CommandBarDropletMotion.swift \
    Tests/OrbitUpgradesRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
