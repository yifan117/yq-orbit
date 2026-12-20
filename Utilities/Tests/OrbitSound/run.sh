#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-sound.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B Tests/OrbitSound/fixtures.py "$scratch"
services=Sources/YQUtilities/Services
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    "$services/Audio/BoostLimiter.swift" "$services/Audio/MusicLaunchSupport.swift" \
    "$services/Audio/MixerRoutingSupport.swift" "$services/QuickTools/MicMuteSupport.swift" \
    Tests/OrbitSoundRegressionTests.swift "$scratch"/*.swift -o "$scratch/sound"
"$scratch/sound"
