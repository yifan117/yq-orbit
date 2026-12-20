#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 2026-12-20. Exercise acceleration recovery against in-memory devices.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-input.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/Methods.swift" <<'PY'
from pathlib import Path
import runpy
import sys

declaration = runpy.run_path("Tests/generate_sources.py")["declaration"]
root = "Sources/YQUtilities/Services/MouseAcceleration/"
service = root + "MouseAccelerationService.swift"
recovery = root + "MouseAccelerationRecovery.swift"

# Only decision methods enter this executable. The HID and file APIs are absent.
Path(sys.argv[1]).write_text(
    "extension DeviceFixture {\n"
    + declaration(service, "    private func applyLinearMode(").replace("private func", "func", 1)
    + declaration(service, "    private func apply(")
    + declaration(service, "    private func ensureRecoveryGuard(")
    + "}\nextension MouseAccelerationRecovery {\n"
    + declaration(recovery, "    private static func service(for").replace("private static", "static", 1)
    + "}\n"
)
PY
swiftc -j 1 -module-cache-path "$scratch/cache" \
    Sources/YQUtilities/Services/MouseAcceleration/MouseAccelerationSupport.swift \
    Tests/OrbitInput/Devices.swift "$scratch/Methods.swift" -o "$scratch/check"
"$scratch/check"
