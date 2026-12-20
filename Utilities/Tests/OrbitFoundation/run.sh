#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions, 20 December 2026.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/foundation.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/Renderer.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

def read(file, prefix):
    return declaration("Sources/YQUtilities/" + file + ".swift", prefix)

renderer = "App/MenuBarRenderer"
monitor = "Services/SystemMonitor/SystemMonitor"
spacing = "App/MenuBarSpacingSupport"
parts = ["import AppKit\n", read(monitor, "enum MemoryPressure {"), read(monitor, "struct SystemSnapshot {"),
         read("Services/Metrics/PowerSampler", "struct PowerReading {"),
         read("Services/Notch/NotchSupport", "enum BatteryWarning:")]
for prefix in ("struct DiskSMARTReading:", "struct DiskDeviceReading:", "enum DiskMenuBarStyle:", "struct DiskReading:"):
    parts.append(read("Services/Metrics/DiskSupport", prefix))
for prefix in ("enum MenuBarMetricSpacing:", "enum MenuBarMetricAppearance:", "enum MenuBarUsageBarSupport {"):
    parts.append(read(spacing, prefix))
parts += ["enum MenuBarSpacingSupport {\n", read(spacing, "    static func blockGlue("), "}\n"]
parts += ["enum MenuBarMetric: String, CaseIterable {\n"]
parts.extend(line + "\n" for line in read(renderer, "enum MenuBarMetric:").splitlines() if line.startswith("    case "))
parts += ["}\n", read(renderer, "enum MenuBarPreset:"), read(renderer, "enum MemoryMenuBarStyle:"),
          read(renderer, "enum MonitorMemoryMetric:"), read(renderer, "enum MenuBarSegment {"),
          read(renderer, "enum MenuBarBlockStyle {"), read(renderer, "enum MenuBarRenderer {")]
parts += [read("Core/SecureInputSupport", "enum SecureInputSupport {"),
          "enum SessionFixture {\n",
          read("Core/SecureInputMonitor", "    private static func sessionHolder(").replace("private static", "static"),
          "}\n"]
Path(sys.argv[1]).write_text("".join(parts))
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$scratch/modules" \
    "$scratch/Renderer.swift" Tests/OrbitFoundation/{Fixtures,main}.swift \
    Sources/YQUtilities/Services/Metrics/{MetricFormat,PeripheralBatterySupport,BatteryPowerSupport,BatteryTimeSupport}.swift \
    -o "$scratch/renderer"
"$scratch/renderer"
