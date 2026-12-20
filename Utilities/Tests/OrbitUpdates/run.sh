#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Run app-only scheduling and toolbar tests in isolation.
set -euo pipefail
cd "$(dirname "$0")/../.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/orbit-updates.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
export TMPDIR="$temp"
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$temp/modules" \
    Sources/YQUtilities/Services/Media/{MediaSupport,MediaVideoTargetEncoder}.swift \
    Sources/YQUtilities/Services/Finder/FinderNewFileToolbarRecovery.swift \
    Tests/OrbitUpdates/main.swift -o "$temp/check"
"$temp/check"
