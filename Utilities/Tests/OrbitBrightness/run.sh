#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/brightness.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/build/brightness-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
display = services + "Display/BrightnessService.swift"
fan = services + "FanControl/FanControlService.swift"
hardware = services + "FanControl/FanControlHardware.swift"
body = Path("Tests/OrbitBrightness/Fixtures.swift").read_text()
body += declaration(hardware, "enum FanControlHardwareError:")
body += "extension LocalProbe {\n"
for name in ["refreshLocalProbe", "applyProbe", "applyProbeSnapshot"]:
    body += declaration(fan, "    private func " + name + "(")
body += "}\nextension MonitorProbe {\n"
body += declaration(display, "    private enum DDCProbe")
body += declaration(display, "    private func ddcProbe(")
body += "}\nLocalProbe.check()\nMonitorProbe().check()\n"
Path(sys.argv[1]).write_text(body)
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -whole-module-optimization -target arm64-apple-macosx14.0 \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" \
    "$services"/Display/{BrightnessSupport,MonitorVolumeKeySettings}.swift \
    "$services"/FanControl/FanControlSupport.swift "$services"/Metrics/TemperatureSensorSelector.swift \
    -o "$scratch/probes"
"$scratch/probes"
