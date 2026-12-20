#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Compile the recording and media methods against synthetic inputs.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/record.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CLANG_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$scratch/cache}"
python3 -B Tests/OrbitRecord/extract.py > "$scratch/Record.swift"
swiftc -j 1 -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Tests/OrbitRecordRegressionTests.swift \
    Sources/YQUtilities/Services/Media/MediaSupport.swift "$scratch/Record.swift" -o "$scratch/check"
"$scratch/check"
