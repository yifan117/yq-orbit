#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Exercise private scan and event helpers in isolation.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/maintenance.XXXXXXXX")
export TMPDIR="$scratch"
trap 'rm -rf "$scratch"' EXIT
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

uninstall = "Sources/YQUtilities/Services/Uninstall/"
app = uninstall + "AppUninstaller.swift"
watcher = uninstall + "TrashAppWatcher.swift"
support = uninstall + "UninstallerSupport.swift"
body = "import CoreServices\nimport Foundation\nenum UninstallerSupport {\n"
body += declaration(support, "    enum LeftoverMatch:")
body += "}\nenum Review {\n"
body += declaration(app, "    enum Category:")
body += declaration(app, "    private struct ScanCandidate")
body += declaration(app, "    private static func dedupe(")
body += declaration(watcher, "    private struct Rename")
body += "}\n"
Path(sys.argv[1]).write_text(body + Path("Tests/OrbitMaintenance/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks"
