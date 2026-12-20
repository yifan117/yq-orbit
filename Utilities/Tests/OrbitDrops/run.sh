#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions for isolated Shelf tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-drops.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/home"
export TMPDIR="$scratch" HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
service = root + "Services/Shelf/ShelfService.swift"
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(root + "Core/Localization.swift", "enum CountAgreement"))
print(Path("Tests/OrbitDrops/Fixtures.swift").read_text())
print("extension Shelf {")
for prefix in [
    "struct Item:", "private func canMergeInternalDrag(", "private func internalDragSources(",
    "private func mergeInternalDrag(", "private func item(withID id: UUID)", "private func item(withID id: UUID,",
    "private func items(withIDs", "private func removeItems(_ ids: Set<UUID>", "private func rewriting(",
    "private func merge(_ additions: [Item], into targetID: UUID)",
    "private func merge(_ additions: [Item], into targetID: UUID, in items:",
    "func dragItems(for items:", "private func appendDragLeaves(",
    "private func fadeOutAndHide(", "private func advanceAutoHideFade(", "private func cancelAutoHideFade(",
    "private var shouldHoldOpen:", "private func updatePointerInsidePanel("
]:
    print(declaration(service, "    " + prefix))
print("}")
print("let suite = TestSuite()")
print("Shelf().checkMerges(suite)")
print("let floating = Shelf()")
print("floating.checkFade(suite)")
print("suite.finish()")
PY
swiftc -swift-version 5 -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/{PrivateFileStore,Shelf/ShelfSupport}.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
