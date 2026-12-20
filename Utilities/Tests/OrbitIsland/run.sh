#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
temp=$(mktemp -d "${TMPDIR:-/tmp}/orbit-island.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
# Only the model and rig. No host view, settings, timers or window.
sed '/^enum NotchMascotSupport {/,$d' Sources/YQUtilities/Services/Notch/NotchMascotSupport.swift > "$temp/Model.swift"
sed '/^final class NotchMascotHostView:/,$d' "${ISLAND_SOURCE:-Sources/YQUtilities/UI/Notch}/NotchMascotView.swift" > "$temp/Rig.swift"
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$temp/cache}" "$temp/Model.swift" "$temp/Rig.swift" Tests/OrbitIsland/main.swift -o "$temp/test"
"$temp/test"
