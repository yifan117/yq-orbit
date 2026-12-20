#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Exercise export and recovery with synthetic data.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-stream.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$scratch/cache}"
python3 -B Tests/OrbitStream/extract.py > "$scratch/Stream.swift"
swiftc -j 1 -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/Media/MediaSupport.swift \
    Sources/YQUtilities/Services/Recorder/RecorderGIFWriter.swift \
    Tests/OrbitStreamRegressionTests.swift "$scratch/Stream.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
