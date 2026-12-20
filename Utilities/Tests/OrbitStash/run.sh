#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions for isolated Shelf checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-stash.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/home"
export TMPDIR="$scratch" HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
shelf = root + "Services/Shelf/ShelfService.swift"
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(root + "Core/Localization.swift", "enum CountAgreement"))
print(Path("Tests/OrbitStash/Fixtures.swift").read_text())
print("extension ShelfDragCompletionContract.Service {")
print(declaration(root + "Services/Shelf/ShelfSupport.swift", "struct ShelfActionRequest:"))
for prefix in [
    "struct Item:", "struct PreparedDrag", "func finishPreparingDrag(", "func finishInternalDrag(",
    "func beginInternalDrag(", "func completeInternalDrag(", "private func eventBelongsToDock(",
    "private func reportPromiseDeliveryProblem(", "private func startContentThumbnails(",
    "private enum ContentThumbnailKind", "private static func contentThumbnailKind(", "private func imageItem(",
    "private func discardOwnedPayloads(", "private func ownedPayloadURLs(", "private func isShelfOwnedFile(",
    "private func sweepOwnedFiles(", "private func cleanTemporaryFiles(",
    "func resolveFileForOpening(", "func resolveActionFiles(", "private static func actionLeaves(",
    "private static func resolutionCandidates(", "private var selectionOrEverything:", "func selectedItems()",
    "private func selectedItems(in", "func dragItems(for items:", "private func appendDragLeaves(",
    "private func item(withID id: UUID)", "private func item(withID id: UUID,", "private func visibleItems(in",
    "private func applyHealedFiles(", "private func retireMissing("
]:
    print(declaration(shelf, "    " + prefix))
print("}")
print("let suite = TestSuite()")
print("OrbitStashRegressionTests.run(suite)")
print("ShelfDragCompletionContract.Service().check(suite)")
print("suite.finish()")
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/{PrivateFileStore,Shelf/ShelfSupport}.swift \
    Tests/OrbitStashRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
