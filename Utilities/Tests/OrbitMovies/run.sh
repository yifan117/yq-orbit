#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Exercise editor commands and conversion choices without opening a window.
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-movies.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

editor = "Sources/YQUtilities/Services/Recorder/RecorderEditorController.swift"
media = "Sources/YQUtilities/Services/Media/MediaService.swift"
fixture = Path("Tests/OrbitMovies/Commands.swift.in").read_text()
body = declaration(editor, "    private func handleKey(") + declaration(editor, "    private func handlePlainKey(")
body += declaration(media, "    private func avconvertPreset(")
Path(sys.argv[1]).write_text(fixture.replace("// Production methods", body))
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/Media/MediaSupport.swift "$scratch/main.swift" -o "$scratch/test"
"$scratch/test"
