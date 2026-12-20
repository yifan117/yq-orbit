#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-arrange.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# Use the production frame, geometry, history and settlement methods. The
# host supplies the window, preference, run-loop and Accessibility boundaries.
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration
base = "Sources/YQUtilities/Services/WindowLayout/"
support = base + "WindowLayoutSupport.swift"
service = base + "WindowLayoutService.swift"
action = declaration(support, "enum WindowLayoutAction:")
assert action.count("    var shortcutID:") == 1
model = action.split("    var shortcutID:")[0] + "}\n#sourceLocation()\n"
for prefix in ["enum WindowLayoutTargetCapability:", "enum WindowLayoutMargin {",
               "enum WindowLayoutGeometry {", "struct WindowLayoutFrame:", "struct WindowLayoutSettledFrame:",
               "struct WindowLayoutWindowKey:", "struct WindowLayoutActiveWindows {", "struct WindowLayoutHistory {"]:
    model += declaration(support, prefix)
for prefix in ["enum WindowLayoutError:", "enum WindowLayoutResult:", "private struct SettleContext {",
               "private struct WindowLayoutTarget {", "private struct WindowLayoutPlacement {"]:
    model += declaration(service, prefix)
methods = ""
for name in ["applyPlacement", "isSnapped", "placement", "finish", "continueSettle", "verified",
             "concludeSettle", "attempt", "shouldUseMaximizeFallback", "accepted"]:
    methods += declaration(service, "    private func " + name + "(")
methods += declaration(service, "    private func setFrame(", overloads=2)
methods += declaration(service, "    private func applyFrame(", overloads=2)
if "    private func moveWithHistory(" in Path(service).read_text():
    methods += declaration(service, "    private func moveWithHistory(")
host = Path("Tests/OrbitArrange/Fixture.swift").read_text()
Path(sys.argv[1]).write_text("import Foundation\nimport CoreGraphics\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite") + model
    + host.replace("// Insert production methods here.", methods))
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" -target arm64-apple-macosx14.0 "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
