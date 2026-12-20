#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/editor-tests.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export PYTHONDONTWRITEBYTECODE=1
cache=${SWIFT_MODULECACHE_PATH:-"$scratch/modules"}
python3 Tests/OrbitEditors/extract.py > "$scratch/main.swift"
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$cache" \
    Sources/YQUtilities/Services/Media/MediaSupport.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
