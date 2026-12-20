#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-backdrops.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B Tests/OrbitBackdrops/extract.py > "$scratch/Checks.swift"
swiftc -j 1 -parse-as-library -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    "$scratch/Checks.swift" Tests/OrbitBackdropsRegressionTests.swift -o "$scratch/check"
"$scratch/check" "$scratch"
