# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.

"""Compile the production policy with in-memory defaults and input events."""
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

print("import AppKit\nimport Carbon.HIToolbox")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
keys = "Sources/YQUtilities/Core/GlobalShortcut.swift"
print(declaration(keys, "struct GlobalShortcutModifiers:"))
print(declaration(keys, "struct GlobalShortcut:"))
fixtures = Path(__file__).with_name("Fixtures.swift.inc").read_text()
services = "Sources/YQUtilities/Services/"
classifier = declaration(services + "SuperKey/SuperKeyService.swift", "    private static func classify(")
policy = "".join(declaration(services + "SystemShortcutTakeover.swift", prefix) for prefix in (
    "    static func setTakeOver(", "    static func isTakenOver(",
    "    private static func approvedCombinationKey(", "    private static func hasAgreement("))
print(fixtures.replace("// CLASSIFIER", classifier).replace("// AGREEMENT", policy))
