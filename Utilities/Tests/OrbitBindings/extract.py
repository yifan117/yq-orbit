# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20. Exercise production declarations with local adapters.
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

fixture = Path("Tests/OrbitBindings/Fixtures.swift.in").read_text()


def insert(marker, file, *prefixes):
    global fixture
    marker = "// " + marker
    assert fixture.count(marker) == 1, marker
    path = "Sources/YQUtilities/" + file + ".swift"
    fixture = fixture.replace(marker, "\n".join(declaration(path, prefix) for prefix in prefixes))


insert("SAMPLE", "Services/QuickTools/QuickToolsSupport", "    static func sampledColor(")
insert("TOGGLE", "Services/QuickTools/ScratchpadService", "    func toggle(")
insert("ITEM", "UI/Notch/NotchComponents", "struct NotchMenuItem {")
insert("MENU", "UI/Notch/NotchScratchpadView", "    private func padItems(")
insert("DEBOUNCE", "Services/KeyboardDebounce/KeyboardDebounceService", "    private func publishRunning(")
insert("RECORDING", "Services/ShortcutRecordingTap", "    private static func watchdogPass(",
       "    private static var drainIsSettled:", "    private static func applyKeyboardSnapshot(")
insert("RELEASE", "UI/ShortcutRecorderButton", "    deinit {")
insert("ACTIVATION", "Services/QuitProtection/QuitProtectionService",
       "    private func start()", "    private func observeActivations(")
insert("HOTKEY", "Services/QuickTools/QuickToolHotkey", "    private static func installSharedHandlerIfNeeded(",
       "    private static func owner(")
insert("HID", "Services/SuperKey/SuperKeyService", "    private func withHIDSystem<",
       "    private func openHIDParameters(")
insert("SOURCE", "Services/SuperKey/SuperKeySupport", "enum SuperKeySource:")
insert("GUARD", "Services/SuperKey/SuperKeyMappingGuard", "        fileprivate init?(source:",
       "        private static func cleanupProcess(")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(fixture)
