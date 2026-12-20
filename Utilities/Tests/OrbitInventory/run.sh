#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-$PWD}/orbit-inventory.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp/" HOME="$tmp" CFFIXED_USER_HOME="$tmp"
python3 -B - "$tmp/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/Switcher/"
source = Path("Tests/OrbitInventory/Inventory.swift.inc").read_text()

def inject(marker, text):
    global source
    key = "// " + marker + "\n"
    assert source.count(key) == 1, marker
    source = source.replace(key, text)

inject("SUITE", declaration("Tests/TestSuite.swift", "final class TestSuite"))
inject("INVENTORY", "".join(declaration(root + "SwitcherWindowInventory.swift", "    private " + prefix)
                            for prefix in ("struct EmptySelectionRefresh:", "func confirmedEmptySelection(",
                                           "func invalidatePendingRefresh(")))
inject("ITEM", declaration(root + "SwitcherModels.swift", "struct SwitcherItem:"))
inject("RESTORE", declaration(root + "SwitcherSupport.swift", "    static func shouldRestoreHiddenApp("))
# Match the shared generator's visibility changes for the existing close fixture.
activator = root + "WindowActivator.swift"
inject("PENDING", declaration(activator, "fileprivate final class SwitcherPendingWindowClose")
       .replace("fileprivate final class", "final class", 1))
inject("CLOSE", "".join(declaration(activator, "    " + prefix)
                        .replace("fileprivate static", "static", 1).replace("private static", "static", 1)
                        .replace("static func finishPendingWindowClose(", "@discardableResult static func finishPendingWindowClose(")
                        for prefix in ("static func closeWindow(", "private static func closableElement(",
                                       "private static func leaveFullscreenToClose(", "static func closeWindowIncludingHiddenState(",
                                       "fileprivate static func finishPendingWindowClose(", "fileprivate static func windowExistsForClose(")))
Path(sys.argv[1]).write_text(source)
PY
swiftc -swift-version 5 -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$tmp/modules}" \
    Tests/SwitcherWindowCloseTests.swift Tests/OrbitInventoryRegressionTests.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
