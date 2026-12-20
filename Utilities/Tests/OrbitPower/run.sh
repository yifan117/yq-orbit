#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 2026-12-20. Exercise the display adapter without macOS display access.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-power.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
# Removing CoreGraphics makes any unmocked display call a compile error.
sed '/^import CoreGraphics$/d' Sources/YQUtilities/Services/Display/LidDisplayDimmer.swift > "$scratch/LidDisplayDimmer.swift"
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    -target arm64-apple-macosx14.0 "$scratch/LidDisplayDimmer.swift" Tests/OrbitPower/DisplayTests.swift \
    -o "$scratch/display"
"$scratch/display"
