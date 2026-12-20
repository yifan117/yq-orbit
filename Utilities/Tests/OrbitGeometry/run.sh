#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-geometry.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

python3 -B - "$scratch/Geometry.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

def source(name):
    folder = "UI" if name.endswith("View") else "Services"
    return f"Sources/YQUtilities/{folder}/Notch/Notch{name}.swift"

fixture = Path("Tests/OrbitGeometry/Fixture.swift").read_text()

def insert(name, *prefixes):
    global fixture
    marker = "// Insert " + name
    assert fixture.count(marker) == 1
    body = ''.join(declaration(source(name), "    " + prefix) for prefix in prefixes)
    fixture = fixture.replace(marker, body)

insert("AppFullscreen", "struct WindowInfo:", "static func onScreenWindows(", "static func window(from ")
insert("MenuBarSpace", "struct Discovery {", "private func currentOwners(")
insert("WatchService", "private struct WindowInfo {", "private static func windowInfo(",
       "private static func watchedWindow(", "private func restartLoop(", "private func cancelLoop(",
       "@MainActor private func readAndSchedule(")
insert("WindowHost", "init(content: AnyView, geometry:", "private func configureOverlay(", "private func connectCanvas(",
       "private func concealForFrameChange(", "private func needsConcealment(")
insert("MascotView", "private func notePetting(", "private func finishPetting(", "private func applyPlacement(",
       "private func setVisibleRegions(")
insert("WatchView", "private var setupStep:")
insert("View", "private func homeFeedbackWidth(")

def lines(name, *prefixes):
    source_lines = Path(source(name)).read_text().splitlines(keepends=True)
    result = []
    for prefix in prefixes:
        line, = [line for line in source_lines if line.startswith("    " + prefix)]
        result.append(line)
    return ''.join(result)

for name, prefixes in {
    "MenuBarSpace": ["private static let refreshInterval:", "private static let minimumSearchInterval:"],
    "WatchSupport": ["static let visibleInterval:", "static let backgroundInterval:"],
    "MascotSupport": ["static let repeatInterval:"],
    "WatchView": ["private enum SetupStep "],
}.items():
    fixture = fixture.replace("// Constants " + name, lines(name, *prefixes))


def block(name, start, stop):
    text = Path(source(name)).read_text()
    assert text.count(start) == text.count(stop) == 1
    return text[text.index(start):text.index(stop)]

extra = (
    "enum NotchLayout {\n"
    + lines("Support", "static let bandLevelMinimumWidth:", "static let bandLevelSpacing:",
            "static let homeReadingMinimumWidth:", "static let homeReadingWidth:")
    + declaration(source("Support"), "    static func homeReadingWidth(") + "}\n"
    + "enum NotchAccessorySupport {\n"
    + declaration(source("AccessorySupport"), "    private static let audioSymbols", closing="]")
    + declaration(source("AccessorySupport"), "    static func symbol(for") + "}\n"
    + "enum NotchCalendarSupport {\n" + block("CalendarSupport", "    private static let linkDetector", "    static let stripJoinWidth:") + "}\n"
    + "enum NotchMenuBarLayout {\n" + declaration(source("Support"), "    static func completeFrames<") + "}\n"
    + "enum NotchMenuBarSpace {\n" + declaration(source("MenuBarSpace"), "    fileprivate static func matchesHost(") + "}\n"
)
Path(sys.argv[1]).write_text(fixture + extra + declaration("Tests/TestSuite.swift", "final class TestSuite"))
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" "$scratch/Geometry.swift" \
    Sources/YQUtilities/Services/Metrics/PeripheralBatterySupport.swift \
    Tests/OrbitGeometryRegressionTests.swift -o "$scratch/check"
"$scratch/check"
