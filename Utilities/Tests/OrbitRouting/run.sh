#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-routing.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
services=Sources/YQUtilities/Services

# Keep the method bodies intact. Omit system imports at the mocked boundaries
# so an unexpected use of the real service fails to compile.
for source in QuickTools/BarcodeDetector QuickTools/WindowActivationPolicy EnhancedUserInterfaceSuspension; do
    sed -E 's/^import (Vision|AppKit|ApplicationServices)$/import Foundation/' \
        "$services/$source.swift" > "$scratch/${source##*/}.swift"
done
sed 's/CGWindowListCopyWindowInfo(/fixtureWindowInfo(/g' "$services/WindowServerSupport.swift" \
    > "$scratch/WindowServerSupport.swift"
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    "$scratch"/*.swift "$services/QuickTools/QuickToolsSupport.swift" \
    "$services/WindowServerTrafficLightHitTest.swift" Tests/OrbitRouting/Checks.swift -o "$scratch/checks"
"$scratch/checks"
