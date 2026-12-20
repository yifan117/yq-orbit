#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-ingest.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

python3 -B - "$scratch/Ingest.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, 'Tests')
from generate_sources import declaration
services = 'Sources/YQUtilities/Services/'
media = services + 'Media/MediaService.swift'
recorder = services + 'Recorder/ScreenRecorderService.swift'
Path(sys.argv[1]).write_text(
    Path('Tests/OrbitIngest/Fixture.swift').read_text()
    + declaration('Tests/TestSuite.swift', 'final class TestSuite')
    + ''.join(declaration(media, name) for name in [
        'struct MediaVideoOptions:', 'enum MediaFailure:', 'private struct MediaFailureBox:',
        'private final class MediaCancellationToken'])
    + 'extension Conversion {\n'
    + ''.join(declaration(media, '    private func ' + name + '(') for name in [
        'convertVideo', 'checkCancellation', 'avconvertPreset', 'drawWatermark', 'watermarkOrigin'])
    + '}\nextension Capture {\n'
    + declaration(recorder, '    private func startPreparedRecording(')
    + '}\n')
PY
swiftc -j 1 -parse-as-library -target arm64-apple-macosx14.0 \
    -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    Sources/YQUtilities/Services/Media/MediaSupport.swift "$scratch/Ingest.swift" -o "$scratch/check"
"$scratch/check"
