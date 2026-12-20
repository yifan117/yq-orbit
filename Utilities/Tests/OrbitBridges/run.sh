#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Modified by YQ Software Solutions on 2026-12-20. Isolate adapter entry and queue tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-bridges.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration
folder = Path("Sources/NowPlayingAdapter")
entry = (folder / "NowPlayingAdapter.swift").read_text()
queue = (folder / "NowPlayingQueue.swift").read_text()
# Exclude the notification loop and substitute the transport, process output
# and native factory. Keep the actual entry point and queue implementation.
entry = entry[:entry.index('/// One adapter process')]
entry = entry[:entry.index('func function<T>')] + entry[entry.index('/// JSONSerialization'):]
start = entry.index('func emit(')
entry = entry[:start] + entry[entry.index('\n}', start) + 2:]
queue = queue.replace('NSClassFromString("MRPlaybackQueueRequest")', 'NSClassFromString("OrbitFixtureRequest")')
source = entry + '\n' + queue
library = 'dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)'
assert source.count(library) == 2
source = source.replace(library, 'Optional<UnsafeMutableRawPointer>.none')
assert 'dlopen(' not in source and 'dlsym(' not in source and 'standardOutput' not in source
Path(sys.argv[1]).write_text(source + '\n' + declaration('Tests/TestSuite.swift', 'final class TestSuite')
                             + Path('Tests/OrbitBridges/Fixture.swift').read_text())
PY
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
if [[ ! -d "$sdk" ]]; then sdk=$(xcrun --show-sdk-path); fi
swiftc -j 1 -target arm64-apple-macosx14.0 -sdk "$sdk" -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    "$scratch/main.swift" Sources/YQUtilities/Services/Notch/NotchPlayback{Source,Command}.swift -o "$scratch/check"
"$scratch/check"
