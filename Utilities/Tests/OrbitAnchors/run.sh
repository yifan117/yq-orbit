#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/OrbitAnchors.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/Checks.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration

source = 'import SwiftUI\n' + Path('Tests/OrbitAnchors/Fixtures.swift').read_text()
source += declaration('Sources/YQUtilities/Services/Notch/NotchSectionPaging.swift', 'enum NotchSectionPaging {')
source += declaration('Tests/TestSuite.swift', 'final class TestSuite {')
source += 'extension MenuPanelRecoveryTests {\n'
for name in ['Queue', 'MenuPanelFocus']:
    source += declaration('Tests/MenuPanelRecoveryTests.swift', '    final class ' + name + ' {')
source += 'final class Host: Fixture {\n'
for name in ['switchMetricPopover', 'closePopoverWithoutAnimation']:
    source += declaration('Sources/YQUtilities/App/AppDelegate.swift', '    private func ' + name + '(').replace('private func', 'func', 1)
source += '}\n}\nextension Launcher {\n'
for prefix in ['@ViewBuilder private var grid:', 'private func toolRail(']:
    source += declaration('Sources/YQUtilities/UI/QuickLauncher/QuickLauncherView.swift', '    ' + prefix)
source += '}\nenum NotchLayout {\n'
layout = 'Sources/YQUtilities/Services/Notch/NotchSupport.swift'
source += ''.join(line for line in Path(layout).read_text().splitlines(True)
                  if line.startswith('    static let tool') and ': CGFloat =' in line)
for name in ['railCapacity', 'railRows', 'railColumns', 'railFits', 'railGap', 'toolTitleInset']:
    source += declaration(layout, '    static func ' + name + '(')
Path(sys.argv[1]).write_text(source + '}\n')
PY
swiftc -j 1 -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" Tests/OrbitAnchorsRegressionTests.swift \
    "$scratch/Checks.swift" -o "$scratch/checks"
"$scratch/checks"
