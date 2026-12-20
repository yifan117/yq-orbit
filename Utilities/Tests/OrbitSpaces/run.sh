#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-spaces.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/Switcher/"
bridge = root + "SpaceWindowBridge.swift"
print("import AppKit\nimport ApplicationServices")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("enum SpaceHopSupport {")
print(declaration(root + "SpaceHopSupport.swift", "    static func isExcludedFromWindowCycle("))
print("}")
print("enum SwitcherFullscreenScopeTests { enum Enumerator { static let raw: [[String: Any]] = [] }")
print(declaration("Tests/SwitcherFullscreenScopeTests.swift", "    enum Bridge {"))
print("}\nextension SwitcherFullscreenScopeTests.Bridge {")
for prefix in ["    private static func windowTags(of", "    static func isExcludedFromWindowCycle("]:
    print(declaration(bridge, prefix))
print("}")
print("enum SwitcherActivationTests { enum Bridge {")
print("static var postEventRecord: ((UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError)?")
for prefix in ["    private enum FocusAttempt", "    private static func postKeyPress("]:
    print(declaration(bridge, prefix).replace("private ", "", 1))
print("} }")
print(Path("Tests/OrbitSpaces/Session.swift.inc").read_text())
print("extension Session {")
for prefix in ["    private func removeTap(", "    private func secureInputChanged("]:
    print(declaration(root + "AppSwitcher.swift", prefix))
print("}")
print("let suite = TestSuite(); OrbitSpacesRegressionTests.run(suite); Session.check(suite); suite.finish()")
PY
swiftc -swift-version 5 -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Tests/OrbitSpacesRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
