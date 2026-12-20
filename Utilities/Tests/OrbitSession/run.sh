#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 2026-12-20. Exercise process snapshots with fixture identities.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-session.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# Compile snapshot and selection code only. Stop before signalling, process
# enumeration or system calls. Run submitted selections synchronously.
python3 -B - "$scratch/ProcessSnapshot.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, 'Tests')
from generate_sources import declaration
service = 'Sources/YQUtilities/Services/KillProcess/KillProcessService.swift'
source = Path(service).read_text()
marker = '    // MARK: - Snapshot'
assert source.count(marker) == 1
start = source.index('    // MARK: - Kill\n')
end = source.index('    private func killBatch(', start)
actions = source[start:end].rsplit('    }', 1)[0] + '    }\n'
actions = actions.replace('DispatchQueue.global(qos: .userInitiated).async', 'submitFixture')
assert 'DispatchQueue' not in actions and 'Darwin.kill' not in actions
Path(sys.argv[1]).write_text(
    'import Foundation\n' + declaration('Tests/TestSuite.swift', 'final class TestSuite')
    + declaration(service, 'struct KillProcessEntry:')
    + 'final class KillProcessService {\n'
    + declaration(service, '    private struct KillTarget {')
    + declaration(service, '    private static func target(for entry:')
    + declaration(service, '    private static func currentTarget(')
    + declaration(service, '    private static func identityMatches(')
    + '    var entries = [KillProcessEntry]()\n    var batches = [[pid_t]]()\n'
    + actions + source[source.index(marker):]
    + '\n' + Path('Tests/OrbitSession/Snapshot.swift').read_text()
)
PY
swiftc -j 1 -parse-as-library -target arm64-apple-macosx14.0 \
    Sources/YQUtilities/Services/KillProcess/KillProcessSupport.swift \
    "$scratch/ProcessSnapshot.swift" -o "$scratch/check"
"$scratch/check"
