#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-layout.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
PYTHONPATH=Tests python3 -B - > "$scratch/main.swift" <<'PY'
from generate_sources import ROOT, declaration

services = "Sources/YQUtilities/Services/"
layout = services + "WindowLayout/"
switcher = services + "Switcher/"
print((ROOT / "Tests/OrbitLayout/Fixtures.swift").read_text())

def extend(name, path, *prefixes):
    print("extension " + name + " {")
    for prefix in prefixes:
        print(declaration(path + ".swift", "    " + prefix))
    print("}")

extend("Pointer", layout + "PointerDisplayService",
       "func moveToNextDisplay(", "private static func destination(")
extend("WindowLayoutGeometry", layout + "WindowLayoutSupport", "static func adjacentDisplayIndex(")
extend("SpaceWindowBridge", switcher + "SpaceWindowBridge",
       "struct Topology {", "static func topology(displayIDsByUUID:")
extend("Hop", switcher + "SpaceHop", "private enum TravelOutcome {", "private func waitForTravel(")
extend("Defaults", "Sources/YQUtilities/Core/Defaults", "private static func distinct<", "static func sanitizedBundleIdentifierList(")
extend("MouseAppExceptionSupport", services + "MouseExceptions/MouseAppExceptionSupport",
       "static func isExecutablePathIdentity(", "static func executablePathIdentity(", "static func identities(")
print(declaration(layout + "WindowLayoutIgnoredApps.swift", "final class WindowLayoutIgnoredApps:"))
print("Pointer.verify(); SpaceWindowBridge.verify(); Hop.verify(); UserDefaults.verify()")
print('print("Orbit layout fixtures passed")')
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    "$scratch/main.swift" -o "$scratch/layout"
"$scratch/layout"
