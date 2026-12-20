# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Compile private production methods in local fixtures.
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
media = services + "Media/MediaService.swift"
rec = services + "Recorder/"


def extend(name, path, *prefixes):
    print("extension " + name + " {")
    for prefix in prefixes:
        print(declaration(path, "    " + prefix))
    print("}")


print(Path("Tests/OrbitStream/Fixtures.swift.in").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
extend("RecorderExporter", rec + "RecorderExporter.swift", "static func supportsFastGIF(",
       "private static func canDecodeGIFRaster(", "private static func presentsFullRaster(")
extend("ScreenshotSupport", services + "QuickTools/ScreenshotSupport.swift",
       "enum BackdropID:", "struct BackdropStyle:")
extend("Plate", rec + "RecorderComposerPlan.swift", "private static func drawFill(",
       "private static func aspectFillRect(", "private static func drawGradient(", "private static func loadImage(")
for name in ("enum MediaFailure:", "private struct MediaFailureBox:", "private final class MediaCancellationToken"):
    print(declaration(media, name))
extend("Jobs", media, "private func stop(", "private func encodeVideoToTargetSize(", "private func mediaFailure(",
       "private struct VideoGeometry", "private func writeImage(", "private func writePDF(",
       "private func encodeStill(", "private func sanitizedImageProperties(")
extend("MediaVideoTargetEncoder", services + "Media/MediaVideoTargetEncoder.swift", "struct Source", "enum EncodeError")
extend("Store", rec + "RecorderTakeStore.swift", "func saveDirectly(", "func discardAudio(",
       "private func removeAudioMaster(")
print(declaration(rec + "RecordingShareService.swift", "enum RecordingShareError:"))
print(declaration(rec + "RecordingSharingSupport.swift", "struct RecordingShareRecord:"))
extend("Shares", rec + "RecordingShareService.swift", "private func deleteRemote(", "private func deletionRequest(")
print(declaration(rec + "RecorderEditDocument.swift", "struct RecorderExportTiming"))
extend("Compositor", rec + "RecorderComposer.swift", "func startRequest(", "private func renderFrame(")
extend("Card", "Sources/YQUtilities/UI/Media/MediaWorkspaceView.swift", "@ViewBuilder private func movieSizing<")
