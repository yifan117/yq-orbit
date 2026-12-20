#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/timeline.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B Tests/OrbitTimeline/extract.py > "$scratch/main.swift"
swiftc -j 1 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Tests/OrbitTimeline/SlotTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
