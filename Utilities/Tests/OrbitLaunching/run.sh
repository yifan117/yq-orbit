#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
src=Sources/YQUtilities/Services/CommandBar
dir=Tests/OrbitLaunching
tmp=$(mktemp -d "${TMPDIR:-/tmp}/orbit-launching.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp/"
# Compile live indexing, browsing and search against in-memory providers.
{
    cat "$dir/Fixture.swift.inc"
    sed -n '/^    private enum PoolSection:/,/^    private func rebuildRunningEntries(/{ /^    private func rebuildRunningEntries(/!p; }
            /^    private func refreshResults()/,/^    private weak var searchedClipboardHistory/{ /^    private weak var searchedClipboardHistory/!p; }
            /^    private func clipboardRows(/,/^    \/\/ MARK: - Selection/{ /^    private func clipboardRows(/,/^    }/!p; }' \
            "$src/CommandBarService.swift"
    echo '}'
    cat "$dir/Checks.swift.inc"
} > "$tmp/main.swift"
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$tmp/modules}" "$tmp/main.swift" \
    "$src"/CommandBar{Emoji,Support,Preferences,Links,QueryMemory}.swift -o "$tmp/check"
"$tmp/check"
