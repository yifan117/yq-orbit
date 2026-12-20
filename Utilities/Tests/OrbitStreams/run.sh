#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-streams.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" CLANG_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$scratch/cache}"
python3 -B Tests/OrbitStreams/extract.py > "$scratch/Streams.swift"
swiftc -j 1 -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$scratch/Streams.swift" Tests/OrbitStreamsRegressionTests.swift -o "$scratch/check"
"$scratch/check"
