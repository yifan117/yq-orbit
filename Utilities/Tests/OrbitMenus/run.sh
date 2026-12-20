#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20: run menu logic against local fixtures.
set -eu
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/menu-tests.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$PWD/build/menu-test-cache}"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration
root = 'Sources/YQUtilities/UI/MenuPanel/'
def read(file, prefix):
    return declaration(root + file + '.swift', prefix)
layout = read('PanelLayout', 'enum PanelSectionID:').split('    var id:')[0]
# Use the real cases, excluding localised titles and service lookups.
source = 'import Foundation\nimport AppKit\n' + declaration('Tests/TestSuite.swift','final class TestSuite')
source += layout.replace(', Identifiable', '') + '}\n#sourceLocation()\n'
source += 'enum Layout {\n' + read('PanelLayout','    static func restoredOrder(')
source += read('PanelLayout','    static func moving<') + '}\n'
source += read('MenuPanelView','    private struct Remaining').replace('private struct', 'struct')
source += read('MixerSection','    static func updating(').replace('static func', 'func')
source += read('ClipboardQuickPanelView','        static func horizontalOffset(').replace('static func', 'func')
source += read('ClipboardQuickPanelView','    private enum Click').replace('private enum','enum')
source += read('MetricDetailView','    private func diskActivity(').replace('private func', 'func')
source += 'final class Curve {\nvar points: [FanControlCurvePoint] = []\n'
for method in ['position(', 'nearestPoint(', 'squaredDistance(', 'temperature(at ', 'movePoint(']:
    source += read('FanControlCurveEditor','    private func ' + method).replace('private func', 'func')
source += '}\n'
source += read('MetricDetailView','struct PanelProcessFeed:').replace('struct PanelProcessFeed: DynamicProperty', 'struct PanelProcessFeed')
source += 'extension Sampler {\n'
source += read('NetworkSection', '    private func refreshAppRows(').replace('private func', 'func')
source += read('MetricDetailView', '    private func refreshProcessRows(').replace('private func', 'func')
source += '}\n'
source += Path('Tests/OrbitMenus/Fixtures.swift').read_text() + '\nrunMenuFixtures()\n'
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target arm64-apple-macosx14.0 "$scratch/main.swift" -o "$scratch/menus"
"$scratch/menus"
