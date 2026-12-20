#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Exercise real history methods with synthetic clipboard and Carbon hosts.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/history.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B Tests/generate_sources.py
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import re
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
support = services + "Clipboard/ClipboardHistorySupport.swift"
history = services + "Clipboard/ClipboardHistoryService.swift"
tests = "Tests/ClipboardFeatureTests.swift"
print(Path("Tests/OrbitHistory/Fixtures.swift").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
for name in ("struct ClipboardHistoryCaptureState", "enum ClipboardHistoryPasteTarget",
             "enum ClipboardHistoryEntryKind", "struct ClipboardHistoryEntry:", "enum ClipboardHistoryEditing",
             "struct ClipboardHistorySearchFolded", "struct ClipboardHistorySearchCandidate",
             "struct ClipboardHistorySearchCache", "enum ClipboardHistorySearch {", "enum ClipboardHistoryBatch",
             "enum ClipboardHistorySensitiveText", "enum ClipboardHistoryImageSupport"):
    print(declaration(support, name))
for line in Path(support).read_text().splitlines():
    if line.startswith(("enum ClipboardHistorySearchSurface:", "typealias ClipboardHistorySearchResults")):
        print(line)
print('enum KeepAwakeAutomationSupport { static let screenLockedKey = "CGSSessionScreenIsLocked"')
print(declaration(services + "KeepAwakeAutomationSupport.swift", "    static func isScreenLocked("))
print("}\nenum ShelfInteractionSupport {")
print(declaration(services + "Shelf/ShelfSupport.swift", "    static func editableImage(in"))
print("}\nenum ScreenshotSupport { static let scrollingCaptureMaximumPixels = 60_000_000")
for name in ("captureScale(fromDPI", "clipboardImageScale("):
    print(declaration(services + "QuickTools/ScreenshotSupport.swift", "    static func " + name))
print("}\nenum ClipboardFeatureTests {")
print(declaration(tests, "    final class QuickPasteHost {"))
print("}\nenum ClipboardPreviewContract {")
print(declaration(tests, "    class Fixture {", scope="enum ClipboardPreviewContract {"))
print("}")
editor = Path("Tests/ClipboardHistoryImageEditorTests.swift").read_text()
print(editor[:editor.index("    private static func pump(")] + "}")
for file in ("QuickPaste", "ClipboardHistoryImageEditor", "ClipboardPreview"):
    print(Path(f"build/generated-tests/{file}.swift").read_text())
print(Path("Tests/OrbitHistoryRegressionTests.swift").read_text())

# Keep Carbon's callback ABI and structs, divert every system call to the recorder.
print("extension ClipboardHistoryService {")
for name in ("registerHotkey", "unregisterHotkey"):
    method = declaration(history, "    private func " + name + "(")
    print(re.sub(r"\b(GetEventDispatcherTarget|InstallEventHandler|GetEventParameter|RegisterEventHotKey|UnregisterEventHotKey)\(",
                 r"Recorder.\1(", method))
print("}")
print("let suite = TestSuite()")
print("OrbitHistoryRegressionTests.run(suite)")
print("ClipboardHistoryService().check(suite)")
print('try checkImageRoutes(suite, directory: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))')
print("suite.finish()")
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
