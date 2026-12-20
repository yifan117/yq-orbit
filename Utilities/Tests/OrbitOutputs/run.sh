#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20. Check priority switching and hub teardown in isolation.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-outputs.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

mixer = "Sources/YQUtilities/Services/Audio/AppVolumeMixer.swift"
methods = declaration(mixer, "    func stop() {", scope="final class AppVolumeMixer:")
methods += declaration(mixer, "    func setPriorityOutputDeviceUID(")
fixture = Path("Tests/OrbitOutputs/Fixture.swift.in").read_text()
Path(sys.argv[1]).write_text("import Foundation\nimport CoreAudio\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(mixer, "struct MixerApp:")
    + "enum Defaults {\n"
    + declaration("Sources/YQUtilities/Core/Defaults.swift", "    static func sanitizedAppOutputDeviceUID(")
    + "}\n" + fixture.replace("// MIXER METHODS", methods))
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    Sources/YQUtilities/Services/Audio/MixerRoutingSupport.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
