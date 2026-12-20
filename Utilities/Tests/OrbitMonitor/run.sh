#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Exercise monitor cache behaviour without hardware.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/orbit-monitor.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

monitor = "Sources/YQUtilities/Services/SystemMonitor/SystemMonitor.swift"
fields = declaration(monitor, "    private struct CachedMemoryReading")
sample = declaration(monitor, "    private func stabilizedMemoryReading(")
Path(sys.argv[1]).write_text(
    "import Foundation\n" + declaration(monitor, "enum MemoryPressure {") + """
enum SystemInfo {
    struct Usage {
        var used, appUsed, total, compressed, cached: UInt64
        var swapUsed: UInt64?
    }
    static var next: Usage?
    static func memoryUsage() -> Usage? { next }
}

final class Monitor {
    private var memoryCache: CachedMemoryReading?
    static var pressure = MemoryPressure.normal
    static func readMemoryPressure() -> MemoryPressure { pressure }
""" + fields + sample + """
    func run() {
        precondition(stabilizedMemoryReading(now: 0) == nil)
        SystemInfo.next = .init(used: 64, appUsed: 40, total: 100, compressed: 5, cached: 4, swapUsed: 9)
        precondition(stabilizedMemoryReading(now: 1)?.isFresh == true)
        Self.pressure = .unknown
        SystemInfo.next?.swapUsed = nil
        let reading = stabilizedMemoryReading(now: 2)
        precondition(reading?.0.swapUsed == 9 && reading?.0.pressure == .normal)
        SystemInfo.next?.total = 0
        Self.pressure = .critical
        for time in [3.0, 4, 5, 14] {
            let held = stabilizedMemoryReading(now: time)
            precondition(held?.isFresh == false && held?.0.pressure == .critical && held?.0.updatedAt == 2)
        }
        precondition(stabilizedMemoryReading(now: 14) == nil)
        SystemInfo.next?.total = 100
        precondition(stabilizedMemoryReading(now: 15)?.isFresh == true)
        SystemInfo.next = nil
        precondition(stabilizedMemoryReading(now: 27.01) == nil)
    }
}
Monitor().run()
print("Monitor memory cache checks passed")
""")
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
