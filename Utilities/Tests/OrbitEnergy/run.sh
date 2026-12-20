#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 2026-12-20. Compile selected production declarations with isolated adapters.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-energy.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import re
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

def read(file, *prefixes):
    return ''.join(declaration('Sources/YQUtilities/Services/' + file + '.swift', p) for p in prefixes)

source = Path('Tests/OrbitEnergy/Fixtures.swift').read_text()
def insert(marker, body):
    global source
    tag = '// Insert ' + marker
    assert source.count(tag) == 1
    source = source.replace(tag, body)

insert('cores', read('Metrics/CPUCoreSampler', 'struct CPUCoreTicks', 'final class CPUCoreSampler'))
insert('power', read('KeepAwakeManager', '    private func setPowerMonitoringEnabled(',
                     '    private func continueAutomaticallyAfterTimerIfNeeded(',
                     '    private static func lidSleepIsAllowed(', '    private func jiggleMousePointer('))
insert('gpu', read('SystemMonitor/SystemMonitor', '    private static func readGPUUsage('))
insert('process', read('SystemMonitor/ProcessUsageService', '    private func forceQuit(',
                       '    func confirmForceQuit(', '    private static func cpuTimePerPid('))
insert("clock", read("Metrics/MetricFormat", "    static func machTimeNanoseconds("))
insert('row', read('SystemMonitor/ProcessUsageService', 'struct ProcessUsage:'))
insert('disk', read('Metrics/DiskProtectionService', '    func eject(_', '    fileprivate func complete('))
insert('state', read('Metrics/DiskProtectionService', 'enum DiskEjectState'))
insert('central', read('Metrics/PeripheralBatterySampler', '    func centralManagerDidUpdateState('))
# Foundation may expose the native registry functions alongside the doubles.
registry = ("IOServiceMatching|IOServiceGetMatchingServices|IOServiceGetMatchingService|"
            "IOIteratorNext|IOObjectRelease|IORegistryEntryCreateCFProperty|IOPMCopyAssertionsByProcess")
source = re.sub(r'\b(' + registry + r')\b', r'fixture\1', source)
Path(sys.argv[1]).write_text(source + declaration('Tests/TestSuite.swift', 'final class TestSuite {'))
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    "$scratch/main.swift" Tests/OrbitEnergyRegressionTests.swift \
    "$services"/{KeepAwakeAutomationSupport,BoundedProcessRunner}.swift \
    "$services"/Metrics/{PeripheralBatterySampler,PeripheralBatterySupport}.swift \
    -o "$scratch/check"
"$scratch/check"
