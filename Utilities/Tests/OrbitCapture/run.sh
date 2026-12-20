#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-capture.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
# Use the same declarations and simulated Carbon and workspace calls as the
# repository tests. No event registration, window creation or app termination.
python3 -B - "$scratch" <<'PY'
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

output = Path(sys.argv[1])
base = "Sources/YQUtilities/Services/QuickTools/"
shortcut = Path("Tests/ShortcutClearingTests.swift").read_text()
carbon = shortcut[shortcut.index("    typealias EventHotKeyRef"):shortcut.index("    enum SymbolicHotKeys")]
quit_tests = "Tests/QuitAppsRuntimeTests.swift"
(output / "Doubles.swift").write_text(
    "import AppKit\nimport Carbon.HIToolbox\nimport UniformTypeIdentifiers\n"
    "extension CaptureFixtures {\n"
    + carbon
    + declaration(base + "QuickToolHotkey.swift", "final class QuickToolHotkey {")
    + declaration(quit_tests, "    final class NSRunningApplication {")
    + declaration(quit_tests, "    final class NSWorkspace {")
    + declaration(base + "QuitAppsPanelController.swift", "final class QuitAppsModel:")
    + "}\n")
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$scratch/modules" \
    Sources/YQUtilities/Services/QuickTools/QuickTogglesSupport.swift \
    "$scratch/Doubles.swift" Tests/OrbitCapture/Runner.swift -o "$scratch/check"
"$scratch/check"
