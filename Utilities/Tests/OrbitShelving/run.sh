#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Exercise app-only methods against private state.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-shelving.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/"
shelf = root + "Shelf/ShelfService.swift"
history = root + "Clipboard/ClipboardHistoryService.swift"
apps = root + "Clipboard/ClipboardIgnoredApps.swift"
print(Path("Tests/OrbitShelving/Fixtures.swift").read_text())
print("extension ShelfFixture {")
for prefix in ["struct Item:", "private func visibleItems(in", "private func selectedItems(in",
               "func dragItems(for items:", "private func appendDragLeaves(",
               "private func item(withID id: UUID,", "private func removeItems(_ ids: Set<UUID>",
               "private func merge(_ additions: [Item], into targetID: UUID, in items:",
               "private func replaceItem(", "private static func batchFace("]:
    print(declaration(shelf, "    " + prefix))
if "    private func rewriting(" in Path(shelf).read_text():
    print(declaration(shelf, "    private func rewriting("))
print("}\nextension HistoryFixture {")
print(declaration(history, "    private func touch("))
print(declaration(apps, "    func sourceSinceLastCheck("))
print("}\nShelfFixture().check()\nHistoryFixture().check()\nprint(\"Shelf and clipboard fixtures passed\")")
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
