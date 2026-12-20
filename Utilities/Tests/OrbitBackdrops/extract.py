# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration as read_declaration


def declaration(path, prefix):
    return read_declaration(str(path), prefix)


root = Path("Sources/YQUtilities")
quick = root / "Services/QuickTools"
support = quick / "ScreenshotSupport.swift"
sharing = quick / "ScreenshotSharingSupport.swift"
share = quick / "ScreenshotShareService.swift"
service = quick / "ScreenshotService.swift"
keys = root / "Core/GlobalShortcut.swift"
settings = root / "UI/Settings/ScreenshotSettings.swift"
popover = root / "UI/Screenshot/ScreenshotBackdropPopover.swift"


def section(path, start, end):
    text = path.read_text()
    first = text.index(start)
    print(text[first:text.index(end, first)])


def members(path, *prefixes):
    for prefix in prefixes:
        print(declaration(path, "    " + prefix))


print("import SwiftUI\nimport Carbon.HIToolbox\nimport ImageIO")
print("enum DefaultsKey {")
for line in (root / "Core/Defaults.swift").read_text().splitlines():
    if line.startswith("    static let screenshot") and ' = "' in line:
        print(line)
print("}")
# Keep storage parsing and modifier semantics. The runner supplies a fixed key layout.
section(keys, "struct GlobalShortcutModifiers:", "    static func clearsShortcut(")
section(keys, "    static let screenshotFullScreenDefault", "    static let radialMenuDefault")
section(keys, "    static func saved(for key:", "    var hasPrintableKey:")
print("}")
print("enum ScreenshotSupport {")
section(support, "    private static let copiedFileMaximumCount", "    private static func copiedCachePath")
section(support, "    static func expandSaveSubfolder", "    struct EditorDrag")
members(support, "private static func copyInfo(", "static func fileName(prefix:", "enum Tool:",
        "enum BackdropID:", "struct BackdropStyle:")
print(next(line for line in support.read_text().splitlines() if "static let confirmationPreviewDurations =" in line))
print("}")
print(declaration(support, "enum ScreenshotDefaultAction:"))
print(declaration(sharing, "struct ScreenshotShareRecord:"))
print("enum ScreenshotSharingSupport {")
members(sharing, "static func activeRecords(", "static func uploadShortcutEnabled(")
print("}")
print(declaration(share, "enum ScreenshotShareError:"))
print("extension Links {")
members(share, "func delete(", "private func removeLocalLink(", "private func saveRecords(",
        "private func loadRecords(", "private func normalizedRecords(")
print("}")
print("extension Capture {")
members(service, "func syncWithPreferences()", "func suspend()", "static func saveDestination(",
        "private static func fileName(")
print("}")
print(declaration(popover, "enum BackdropPickerAssets {"))
print("extension Swatches {")
members(popover, "private func savedSwatch(")
print("}")
print("extension Settings {")
members(settings, "private var defaultAction:")
section(settings, "    private var defaultActionRow:", "    private var previewFocusRow:")
print("}")
print(Path("Tests/OrbitBackdrops/Runner.swift").read_text())
