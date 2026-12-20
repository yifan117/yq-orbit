#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20. Compile production methods with in-memory fixtures.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-copying.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/"
def extract(file, *prefixes):
    return "".join(declaration(base + file + ".swift", prefix) for prefix in prefixes)

def constants(file, *prefixes):
    lines = Path(base + file + ".swift").read_text().splitlines()
    return "\n".join(next(line for line in lines if line.startswith(prefix)) for prefix in prefixes)

support = "Services/Clipboard/ClipboardHistorySupport"
history = "Services/Clipboard/ClipboardHistoryService"
scratchpad = "Services/QuickTools/ScratchpadSupport"
rename = "Services/Finder/FinderRenameService"
print("import Foundation")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(extract(support, "enum ClipboardHistoryEntryKind", "struct ClipboardHistoryEntry:",
              "struct ClipboardHistorySearchFolded", "struct ClipboardHistorySearchCandidate",
              "struct ClipboardHistorySearchCache", "enum ClipboardHistorySearch {"))
print(constants(support, "enum ClipboardHistorySearchSurface:", "typealias ClipboardHistorySearchResults"))
print("enum ClipboardHistoryEditing {", constants(support, "    static let previewCharacters"), "}")
print("enum ScratchpadSupport {")
print(constants(scratchpad, "    private static let taskLine ="))
print(extract(scratchpad, "    static func completesEmptyTaskBox("), "}")
print(extract(rename, "enum FinderFocus {"))
print(extract("Services/Finder/FinderCommands", "enum FinderRenameSupport {"))
print("enum SelectedTextReader {")
print(extract("Services/SelectedTextReader", "    struct Selection {", "    static func read(processID:",
              "    private static func copyElement(", "    private static func copyString(",
              "    private static func copyValue("), "}")
parts = {
    "CAPTURE": extract(history, "    private enum CapturedContent", "    private func matchingEntry(",
                       "    private static func sha256Hex(").replace("private ", ""),
    "SEARCH": extract(history, "    func cancelSearch(", "    func filteredEntries("),
    "PANEL": extract(history, "    func promptNote(", "    func showHistoryWindow("),
    "IMAGE": extract(history, "    enum ThumbnailSource:", "    private static func key(for source:",
                     "    private static func thumbnail(for source:"),
    "FINDER": extract(rename, "    private func focusedRole(")
              + extract("Services/Finder/FinderCutPaste", "    private func isEditingText("),
    "IMPORT": extract("Services/Finder/FinderNewFileService", "    static func importTemplate("),
    "RESTORE": extract("Services/TransientPaste", "    private func scheduleRestore("),
    "OCR": extract("UI/MenuPanel/ClipboardEntryPreviewSidebar", "    private func finishCopyText("),
    "EDITOR": extract("UI/PlainTextEditor", "        func textView(_ textView: NSTextView, shouldChangeTextIn")
}
fixture = Path("Tests/OrbitCopying/Fixtures.swift").read_text()
for name, method in parts.items():
    marker = "// " + name + "_SOURCE"
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, method)
print(fixture)
print(Path("Tests/OrbitCopyingRegressionTests.swift").read_text())
print("let suite = TestSuite()")
for name in ("OrbitCopyingRegressionTests", "Panel", "Images", "Finder", "Imports", "Paste", "Editor"):
    print(name + ".run(suite)")
print("suite.finish()")
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
