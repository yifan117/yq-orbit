#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-cleanup.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

def extract(path, names):
    return ''.join(declaration('Sources/YQUtilities/Services/' + path, '    ' + name) for name in names)

# Compile only the batch coordinator. The process, signal and authorisation
# layers are deliberately absent, even in failing test cases.
batch = extract('KillProcess/KillProcessService.swift', [
    'private enum DirectKillResult', 'private struct KillTarget', 'private struct AdminKillTarget',
    'private func killBatch(', 'private static func requestAdminTermination('])
assert 'Darwin.kill' not in batch and ' Process(' not in batch
support = extract('AutoQuit/AutoQuitSupport.swift', [
    'enum WindowEvidence', 'struct MinimizedWindows', 'static func needsRoleCheck(', 'static func confirmsRestore('])
scan = extract('AutoQuit/AutoQuitService.swift', [
    'private func standardWindows(', 'private func reconcileRestore(', 'private func trackMinimized(',
    'private func clearMinimizedWindow('])
template = Path('Tests/OrbitCleanup/Checks.swift').read_text()
Path(sys.argv[1]).write_text(template.replace('// BATCH', batch).replace('// SUPPORT', support).replace('// SCAN', scan))
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" -target arm64-apple-macosx14.0 "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
