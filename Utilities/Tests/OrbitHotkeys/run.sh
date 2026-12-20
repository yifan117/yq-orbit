#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-hotkeys.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
python3 -B Tests/OrbitHotkeys/extract.py > "$scratch/main.swift"
swiftc -swift-version 5 -j 1 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    Tests/OrbitHotkeysRegressionTests.swift \
    Sources/YQUtilities/Services/SuperKey/SuperKeySupport.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
