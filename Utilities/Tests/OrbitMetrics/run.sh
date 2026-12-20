#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# YQ Software Solutions, 2026-12-20. Added isolated system sampler checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-metrics.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"

# Use the same declaration reader as the main test target. The generated
# executable has no process reader, registry lookup, notification or SMC port.
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import runpy
import sys

declaration = runpy.run_path("Tests/generate_sources.py")["declaration"]
services = "Sources/YQUtilities/Services/"

def extract(file, *prefixes):
    return "".join(declaration(services + file + ".swift", prefix) for prefix in prefixes)

def field(file, prefix):
    lines = Path(services + file + ".swift").read_text().splitlines(keepends=True)
    line, = (line for line in lines if line.startswith("    private " + prefix))
    return line

process = "SystemMonitor/ProcessUsageService"
power = "Metrics/PowerSampler"
disk = "Metrics/DiskSampler"
smc = "SystemMonitor/SMCClient"
source = "import Foundation\n"
source += extract(process, "struct ProcessUsage:")
source += extract(power, "struct PowerReading {")
source += extract("SystemMonitor/MonitorAlertService", "struct DiskAlertGate")
source += "enum PowerSampler {\n" + extract(power, "    private static func decode(",
                                           "    private static func intValue(") + "}\n"
source += "enum DiskSampler {\n" + field(disk, "static let maxGap:")
source += extract(disk, "    private struct Activity {") + "}\n"
source += "final class ProcessUsageService {\n"
for name in ("let cacheLock ", "let staleCacheSeconds:", "let maximumCachedRows ",
             "var snapshots:", "var sampling:"):
    source += field(process, name)
source += extract(process, "    private struct CachedRows {", "    private func refresh(",
                  "    private func cachedRows(", "    private func limitedRows(",
                  "    private static func energyRows(").replace("ProcessInfo.processInfo.systemUptime", "Fixture.now")
source += "}\n"
source += extract(smc, "struct SMCParamStruct {", "struct SMCVersion {", "struct SMCPLimitData {",
                  "struct SMCKeyInfoData {")
source += "final class SMCClient {\n"
for command in ("cmdReadKey", "cmdKeyFromIndex", "cmdKeyInfo"):
    source += field(smc, "static let " + command + ":")
source += extract(smc, "    struct Key {", "    func keys(where", "    func key(named",
                  "    private func descriptor(", "    private func keyCount(",
                  "    private static func fourCC(",
                  "    private static func fourCCString(") + "}\n"
source += Path("Tests/OrbitMetrics/Checks.swift").read_text()
Path(sys.argv[1]).write_text(source)
PY

swiftc -j 1 -module-cache-path "$scratch/modules" "$scratch/main.swift" \
    Sources/YQUtilities/Services/Metrics/{MetricFormat,DiskSupport}.swift -o "$scratch/check"
"$scratch/check"
