#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Run panel tests with in-memory dependencies.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/orbit-appearance.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Core/{AppAppearance,AppKitExtensions,LiquidGlassSupport}.swift \
    Sources/YQUtilities/App/AppAppearanceController.swift \
    Sources/YQUtilities/UI/MenuPanel/PanelInteractionState.swift \
    Tests/OrbitAppearance/main.swift -o "$scratch/checks"
"$scratch/checks"
