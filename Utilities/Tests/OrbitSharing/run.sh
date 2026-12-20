#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions for Orbit Utilities.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-sharing.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/home"
export TMPDIR="$scratch" HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home"
python3 -B - > "$scratch/Sharing.swift" <<'PY'
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/"
def emit(path, *prefixes, host=None):
    if host:
        print("extension " + host + " {")
    for prefix in prefixes:
        print(declaration(root + path + ".swift", ("    " if host else "") + prefix))
    if host:
        print("}")

print("import AppKit\nimport UniformTypeIdentifiers")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
emit("ImageThumbnailer", "static func thumbnail(for image:", "private static func draw(",
     "private static func pixelSize(", host="Bitmap")
emit("Notch/NotchDownloadService", "func stop()", "private func cancelFolderWork(",
     "private func unsubscribeFromProgress(", host="Downloads")
emit("Media/MediaSupport", "enum MediaTool:")
emit("Media/MediaSupport", "static func inputMatchesTool(", host="MediaSupport")
emit("Notch/NotchFileToolsSupport", "static func optimizationTool(", "static func destinationIsOutsideInputs(",
     host="NotchFileToolsSupport")
emit("Notch/NotchFileToolsService", "func mediaDropContent(", host="Drop")
emit("Recorder/RecordingSharingSupport", "struct RecordingShareRecord:")
emit("Recorder/RecordingSharingSupport", "static func activeRecords(", host="RecordingSharingSupport")
emit("Recorder/RecordingShareService", "enum RecordingShareError:")
emit("Recorder/RecordingShareService", "func delete(", "private func removeLocalLink(", "private func loadRecords(",
     "private func saveRecords(", "private func prepareRecordIndex(", "private func normalizedRecords(", "func refresh(", host="Links")
emit("Shelf/ShelfSupport", "enum ShelfDockDragSupport", "enum ShelfEdge:", "struct ShelfEdgeMatch:",
     "struct ShelfEdgeScreen:", "enum ShelfEdgeDragSupport")
emit("Shelf/ShelfSupport", "static func canAdd(", "static func containsKeptFile(", "static func writeGeneratedFile(",
     host="ShelfPersistenceSupport")
emit("Shelf/ShelfFilePromiseTransfer", "static func discard(", host="ShelfFilePromiseTransfer")
emit("Shelf/ShelfService", "private func handleDragForDock(", "private func startDockedWatchdog(", host="Dock")
emit("Shelf/ShelfService", "func shelveGeneratedFile(", "private func adoptGeneratedFile(",
     "private func cleanTemporaryFiles(", "private func isShelfOwnedFile(", "private enum ContentThumbnailKind",
     "private func patchContentThumbnail(", "private func installThumbnail(", host="Shelf")
PY
cat Tests/OrbitSharing/Fixtures.swift >> "$scratch/Sharing.swift"
swiftc -j 1 -parse-as-library -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/PrivateFileStore.swift Tests/OrbitSharingRegressionTests.swift \
    "$scratch/Sharing.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
