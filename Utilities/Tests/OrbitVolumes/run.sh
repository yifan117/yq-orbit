#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-volumes.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
python3 -B Tests/OrbitVolumes/fixtures.py "$scratch"
audio=Sources/YQUtilities/Services/Audio
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$audio/MixerRoutingSupport.swift" "$audio/MusicLaunchSupport.swift" \
    Tests/MixerLevelCompensationTests.swift Tests/SoundOutputSwitchTests.swift \
    Tests/OrbitVolumesRegressionTests.swift "$scratch"/*.swift -o "$scratch/check"
"$scratch/check"
