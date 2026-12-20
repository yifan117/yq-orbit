#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-lighting.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/cache}"

python3 -B - "$scratch" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
import generate_sources as generator
from generate_sources import declaration

scratch = Path(sys.argv[1])
generator.OUTPUT = scratch
generator.main()
services = "Sources/YQUtilities/Services/"
fans = services + "FanControl/FanControlService.swift"
hardware = services + "FanControl/FanControlHardware.swift"
brightness = services + "Display/BrightnessService.swift"
fixture = Path("Tests/OrbitLighting/Fixture.swift.in").read_text()
for name, body in {
    "REFRESH": declaration(brightness, "    func refresh(force:"),
    "FAN": declaration(hardware, "    private struct Fan {")
           + declaration(hardware, "    private func writeManualPair("),
    "REQUESTS": "".join(declaration(fans, "    private func " + name + "(")
                        for name in ["send", "retireConnection", "openHelperConnection", "proxy"]),
    "ASSERTIONS": declaration("Tests/TestSuite.swift", "final class TestSuite {"),
    "QUEUE": declaration("Tests/MixerOutputAdjustmentTests.swift", "    final class Queue {"),
}.items():
    assert fixture.count("// " + name) == 1
    fixture = fixture.replace("// " + name, body)
(scratch / "main.swift").write_text(fixture)

# Reuse the existing fake DDC bus and generated service without the mixer or SwiftUI panel.
speakers = Path("Tests/DisplaySpeakerVolumeTests.swift").read_text()
service = (scratch / "DisplaySpeakerService.swift").read_text()
end = speakers.index("    @discardableResult\n    static func connect(")
start = service.rindex("#sourceLocation(file:", 0, service.index("    struct AudioRoute {"))
(scratch / "Speakers.swift").write_text(speakers[:end] + service[start:])
PY
display=Sources/YQUtilities/Services/Display
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$display/BrightnessSupport.swift" "$display/MonitorVolumeKeySettings.swift" \
    Sources/YQUtilities/Services/KeepAwakeAutomationSupport.swift Tests/DisplayRestorationTests.swift "$scratch/DisplayRestoration.swift" \
    Tests/SoftwareDimmingRouteTests.swift "$scratch/SoftwareDimmingRow.swift" "$scratch/SoftwareDimmingRoute.swift" \
    "$scratch/Speakers.swift" Tests/OrbitLightingRegressionTests.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
