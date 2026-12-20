#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/OrbitSystem.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/cache}"

# Compile only pure declarations. No IOKit, media or accessibility requests.
python3 -B - "$scratch" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
root = Path(sys.argv[1])
power = services + "SystemInfo.swift"
video = services + "VideoThumbnailer.swift"
(root / 'Samples.swift').write_text(
    "import Foundation\nimport CoreMedia\n"
    + declaration(power, "struct BatteryInfo:")
    + "enum Samples {\n"
    + declaration(power, "    static func batteryInfo(")
    + declaration(video, "    static func sampleTime(")
    + "}\n")
PY

cat > "$scratch/main.swift" <<'SWIFT'
import Foundation
import CoreMedia

let unknown = Samples.batteryInfo(from: ["Current Capacity": 1, "Max Capacity": 8])
precondition(unknown.percent == 13 && !unknown.isCharging && !unknown.isOnBattery && !unknown.isOnExternalPower)
let flat = Samples.batteryInfo(from: ["Current Capacity": 9, "Max Capacity": 0,
                                     "Power Source State": "Battery Power"])
precondition(flat.percent == 9 && flat.isOnBattery && !flat.isOnExternalPower)
let charging = Samples.batteryInfo(from: ["Current Capacity": 31, "Is Charging": true,
                                         "Power Source State": "AC Power"])
precondition(charging.percent == 31 && charging.isCharging && charging.isOnExternalPower && !charging.isOnBattery)
for duration: CMTime? in [nil, .invalid, .indefinite, .zero, CMTime(value: -1, timescale: 1)] {
    precondition(Samples.sampleTime(duration) == .zero)
}
let short = Samples.sampleTime(CMTime(value: 3, timescale: 2))
precondition(short.value == 90 && short.timescale == 600)
let long = Samples.sampleTime(CMTime(value: 30, timescale: 1))
precondition(long.value == 600 && long.timescale == 600)
print("Orbit system samples passed (10 checks)")
SWIFT

swiftc -j 1 -target arm64-apple-macosx14.0 "$scratch/Samples.swift" "$scratch/main.swift" -o "$scratch/samples"
"$scratch/samples"
