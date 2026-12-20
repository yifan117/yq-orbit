#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20: Isolated click service checks.
set -eu
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
python3 - <<'PY'
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import subprocess
from generate_sources import declaration

service = "Sources/YQUtilities/Services/DockClick/DockClickService.swift"
support = "Sources/YQUtilities/Services/DockClick/DockClickSupport.swift"
source = """
import Foundation
import CoreGraphics

// No Accessibility objects, preferences or application instances.
enum DockClickSupport {
"""
for prefix in ["    static func isVerifiedMinimizeAll(", "    static func effectiveHasUnminimized(",
               "    static func action("]:
    source += declaration(support, prefix)
source += "}\n" + declaration(support, "enum DockClickAction:")
source += """
enum Checks {
    typealias AXUIElement = Int
    enum DefaultsKey {
        static let dockClickCycleWindows = "cycle"
        static let dockClickMinimize = "minimize"
        static let dockClickHide = "hide"
    }
    struct UserDefaults {
        static let standard = UserDefaults()
        func bool(forKey key: String) -> Bool { fatalError("Unexpected preference lookup") }
    }
"""
for prefix in ["    private struct WindowInventory", "    private struct ClickOptions",
               "    private enum MinimizeMenuOutcome", "    private struct MinimizeMenu"]:
    source += declaration(service, prefix)
source += "}\n" + Path("OrbitDock/Checks.swift").read_text() + "\nChecks.run()\n"
with TemporaryDirectory(prefix="orbit-dock-") as temp:
    work = Path(temp)
    main = work / "main.swift"
    main.write_text(source)
    program = work / "check"
    subprocess.run(["swiftc", "-j", "1", "-target", "arm64-apple-macosx14.0",
                    "-module-cache-path", os.environ.get("SWIFT_MODULECACHE_PATH", work / "modules"), main, "-o", program],
                   check=True, env=dict(os.environ, TMPDIR=temp))
    subprocess.run([program], check=True)
PY
