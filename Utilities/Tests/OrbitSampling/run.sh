#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/orbit-sampling.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
monitor = root + "Services/SystemMonitor/SystemMonitor.swift"
usage = root + "Services/SystemMonitor/ProcessUsageService.swift"
ui = root + "UI/"
fixture = Path("Tests/OrbitSampling")
out = (fixture / "Sampling.swift").read_text()
out += declaration("Tests/TestSuite.swift", "final class TestSuite")
out += declaration(usage, "struct ProcessUsage:")
out += "extension SystemMonitorCPUTests { final class Monitor: ScriptedHost {\n"
out += declaration(monitor, "    private func readCPUUsage(").replace("private func", "func", 1)
out += "} }\n"

def methods(owner, path, *names):
    global out
    out += "extension " + owner + " {\n"
    for name in names:
        method = declaration(path, "    " + name.lstrip("@"))
        if name.startswith("@"):
            method = method.replace("private func", "@ViewBuilder private func", 1)
        out += method
    out += "}\n"

methods("SystemMonitor", monitor, "func setMenuBarActive(", "func setAlertsActive(",
        "private func setSamplingActive(", "private func installPowerSourceObserver(",
        "private func powerSourceDidChange(")
methods("Processes", usage, "private func scheduleNetworkSample(", "private func sampleNetworkActivity(",
        "private func withForceQuitIdentity(")
methods("Latency", root + "Services/Metrics/SpeedTest.swift", "private func measureLatency(",
        "private func completeProbe(", "private static func isSuccessful(")
out += (fixture / "Panels.swift").read_text()
out += declaration(monitor, "enum MemoryPressure {")
out += declaration(ui + "MenuPanel/MetricDetailView.swift", "private struct MetricDetailRow:")
renderer = root + "App/MenuBarRenderer.swift"
out += declaration(renderer, "enum MenuBarBlockStyle {")
methods("MenuBarRenderer", renderer, "static func usageBarSize(")
methods("MenuBarUsageBarSupport", root + "App/MenuBarSpacingSupport.swift", "static func clampedFraction(")
methods("Panels", ui + "MenuBarMetricsPreview.swift", "private func usageBarBlock(", "private func usageGauge(")
methods("Panels", ui + "MenuPanel/DiskSection.swift", "@private func protectionBlock(", "private func ejectButton(")
methods("Panels", ui + "MenuPanel/NetworkSection.swift", "@private func speedBlock(", "private func speedReadings(")
methods("Panels", ui + "MenuPanel/MetricDetailView.swift", "@private func detailRow(", "private func detailValue(")
out += """
let suite = TestSuite()
SystemMonitorCPUTests.run(suite)
SystemMonitorCPUTests.Monitor().checkFailure(suite)
OrbitSamplingRegressionTests.run(suite)
SystemMonitor().check(suite)
Processes().check(suite)
Latency().check(suite)
MainActor.assumeIsolated { Panels().check(suite) }
suite.finish()
"""
Path(sys.argv[1]).write_text(out)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" \
    Tests/SystemMonitorCPUTests.swift Tests/OrbitSamplingRegressionTests.swift \
    -o "$scratch/check"
"$scratch/check"
