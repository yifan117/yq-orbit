#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20. Exercise the app-only reconciliation pass.
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-mixing.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import runpy, sys

declaration = runpy.run_path("Tests/generate_sources.py")["declaration"]
source = "Sources/YQUtilities/Services/Audio/AppVolumeMixer.swift"
mixer = Path(source).read_text()
start = mixer.index("    private func reconcileEngines(with apps:")
end = mixer.index("    fileprivate func reconcileAudioConfigurationChanges(", start)
fixture = Path("Tests/OrbitMixing/Fixture.swift.in").read_text()
code = (declaration(source, "struct MixerApp:")
        + declaration(source, "private protocol GainEngine:").replace("private protocol", "protocol")
        + fixture.replace("// INSERT MIXER METHODS", mixer[start:end]
                          + declaration(source, "    private static func coalescingAppsWithDuplicateIDs(")
                          + declaration(source, "    private func keepsTapAtUnity(")))
Path(sys.argv[1]).write_text("import CoreAudio\nimport Foundation\n" + code)
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/Audio/MixerRoutingSupport.swift "$scratch/main.swift" -o "$scratch/reconcile"
"$scratch/reconcile"
