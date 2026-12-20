#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-housekeeping.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" CFFIXED_USER_HOME="$scratch"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

auto = 'Sources/YQUtilities/Services/AutoQuit/AutoQuitService.swift'
source = Path('Tests/OrbitHousekeeping/Checks.swift.in').read_text()
def insert(key, body):
    global source
    marker = '// Insert ' + key
    assert source.count(marker) == 1
    source = source.replace(marker, body)

insert('suite', declaration('Tests/TestSuite.swift', 'final class TestSuite {'))
insert('support', declaration('Sources/YQUtilities/Services/AutoQuit/AutoQuitSupport.swift',
                              '    static func needsWindowWatchRetry('))
insert('watch', declaration(auto, '    private struct WindowWatchRetryState') +
       ''.join(declaration(auto, '    private func ' + name + '(') for name in [
           'refreshWindows', 'updateWindowWatch', 'scheduleWindowWatchRetry',
           'retryWindowWatch', 'rearmWindowWatchRetries']))
insert('picker', declaration('Sources/YQUtilities/UI/Settings/AppBundleList.swift',
                             '    private var appPickerSheet:'))
Path(sys.argv[1]).write_text(source)
PY
swiftc -swift-version 5 -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    "$scratch/main.swift" Tests/OrbitHousekeepingRegressionTests.swift \
    Sources/YQUtilities/Services/KeepAwakeAutomationSupport.swift -o "$scratch/check"
"$scratch/check"
