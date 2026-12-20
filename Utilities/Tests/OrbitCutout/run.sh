#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-cutout.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/"
python3 -B Tests/OrbitCutout/extract.py > "$scratch/main.swift"
swiftc -swift-version 5 -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/Notch/NotchNotificationReaderCore.swift \
    Tests/{NotchNotificationReaderTests,OrbitCutoutRegressionTests}.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
