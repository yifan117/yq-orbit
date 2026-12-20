#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-cooling.XXXXXXXX")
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
# Keep the existing service doubles without loading the rest of the panel tests.
resume = Path("Tests/FanControlResumeTests.swift").read_text()
(scratch / "ResumeFixture.swift").write_text(resume[:resume.index("    static func run(")] + "}\n")

root = "Sources/YQUtilities/"
services = root + "Services/"
fan = services + "FanControl/FanControlService.swift"
smc = services + "SystemMonitor/SMCClient.swift"
battery = services + "Metrics/PeripheralBatterySampler.swift"
alerts = root + "UI/Settings/MonitorAlertsControls.swift"
defaults = Path(root + "Core/Defaults.swift").read_text().splitlines(True)
source = Path("Tests/OrbitCooling/Fixtures.swift.in").read_text()
source += declaration("Tests/TestSuite.swift", "final class TestSuite {")
source += "enum DefaultsKey {\n" + "".join(line for line in defaults if line.startswith("    static let fanControl")) + "}\n"
source += declaration(services + "Metrics/PeripheralBatterySupport.swift", "struct BluetoothBatteryReading:")
for name in ["SMCParamStruct", "SMCVersion", "SMCPLimitData", "SMCKeyInfoData"]:
    source += declaration(smc, "struct " + name + " {")
for fixture, path, prefixes in [
    ("Registration", fan, ["static func restoreRegistrationAfterFailedRemoval("]),
    ("Transport", smc, ["enum WriteError:", "struct Key {", "func writeBytes("]),
    ("Registry", battery, ["private static func readMatchingServices("]),
    ("Reader", battery, ["func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor"]),
    ("Card", root + "UI/MenuPanel/FanControlSection.swift", ["private var statusText:"]),
    ("Alerts", alerts, ["private var tiles:", "private func alertCaption(", "private struct Limit {",
                        "@ViewBuilder private var availableAlertTokens:", "private func thresholdToken("]),
]:
    source += "extension " + fixture + " {\n"
    for prefix in prefixes:
        source += declaration(path, "    " + prefix)
    source += "}\n"
(scratch / "Cooling.swift").write_text(source)
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$services"/FanControl/{FanControlSupport,FanControlResumeSupport}.swift \
    "$services"/Metrics/TemperatureSensorSelector.swift \
    Tests/FanControl{Hardware,Recovery}Tests.swift Tests/OrbitCoolingRegressionTests.swift \
    "$scratch"/{ResumeFixture,FanControlResume,FanControlRecovery,FanControlHardwareContract,Cooling}.swift \
    -o "$scratch/check"
"$scratch/check"
