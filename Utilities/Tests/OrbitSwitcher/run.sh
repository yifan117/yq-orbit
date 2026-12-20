#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-switcher.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
source_dir=Sources/YQUtilities/Services/Switcher
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/modules}" \
    "$source_dir/SwitcherWindowEvents.swift" "$source_dir/SwitcherExclusiveFullscreenWatch.swift" \
    Tests/OrbitSwitcher/main.swift -o "$scratch/events"
"$scratch/events"
