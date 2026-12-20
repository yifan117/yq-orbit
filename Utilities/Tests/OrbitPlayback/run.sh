#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
temp=$(mktemp -d "${TMPDIR:-/tmp}/orbit-playback.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
# Reuse the production declaration extractor. The doubles never host a window.
python3 -B - "$temp" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

root = 'Sources/YQUtilities/'
source = Path('Tests/OrbitPlayback/Fixtures.swift').read_text()
for name, directory, prefix in [
    ('NotificationService', 'Services', '    private func placeNative()'),
    ('View', 'UI', '    @ViewBuilder private var content:'),
    ('FilesView', 'UI', '    private var shelfActions:'),
]:
    marker = '// Insert ' + name
    assert source.count(marker) == 1
    source = source.replace(marker, declaration(f'{root}{directory}/Notch/Notch{name}.swift', prefix))
Path(sys.argv[1], 'Playback.swift').write_text(source)
PY
swiftc -j 1 -parse-as-library -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$temp/cache}" "$temp/Playback.swift" -o "$temp/check"
"$temp/check"
