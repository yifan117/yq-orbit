# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Reuse production declarations and the recorder preparation fixtures.
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
rec = services + "Recorder/"
screen = rec + "ScreenRecorderService.swift"
media = services + "Media/MediaService.swift"
view = "Sources/YQUtilities/UI/Media/MediaWorkspaceView.swift"


def extend(target, path, *prefixes):
    print("extension " + target + " {")
    for prefix in prefixes:
        print(declaration(path, "    " + prefix))
    print("}")


print(Path("Tests/OrbitRecord/Fixtures.swift").read_text())
extend("RecorderSupport", rec + "RecorderSupport.swift", "struct Region:",
       "static func pendingStartIsAuthorized(", "static func rebuildsAppTap",
       "static func exceptedOwnWindowIDs(")
extend("RecorderWriter", rec + "RecorderWriter.swift", "static func onMainRunLoop(")
extend("Capture", rec + "RecorderCaptureEngine.swift", "private static func filter(")
extend("Tap", rec + "RecorderSystemAudioTap.swift", "private func rebuildTapIfProcessesChanged(")
extend("Stop", screen, "func stop(reason:")

# Use the same virtual clock and service as the generated countdown tests.
extend("ScreenshotCountdownTests", "Tests/ScreenshotCountdownTests.swift", "final class Clock")
print("enum RecorderPreparationTests {")
for name in ("enum AppFeature", "struct UserDefaults", "struct Permissions", "enum QuickToolHUD",
             "final class Indicator", "class Fixture"):
    print(declaration("Tests/RecorderPreparationTests.swift", "    " + name))
print("final class Service: Fixture {")
print("func beginRecording(region: RecorderSupport.Region, generation: Int) { fatalError() }")
for method in ("pendingStartIsAuthorized", "prepareCountdown", "invalidatePendingStart",
               "startCountdown", "tickCountdown"):
    print(declaration(screen, "    private func " + method + "(")
          .replace("private func", "func", 1)
          .replace("DispatchQueue.main.asyncAfter", "ScreenshotCountdownTests.Clock.main.asyncAfter"))
print("} }")
extend("ScreenshotSupport", services + "QuickTools/ScreenshotSupport.swift", "static func sanitizedDelay(")

for name in ("struct MediaImageBatchItemResult:", "struct MediaResult:", "enum MediaFailure:",
             "enum MediaServiceState:", "private extension MediaServiceState",
             "private final class MediaCancellationToken", "private final class AsyncResultBox",
             "private struct MediaFailureBox:", "final class MediaWorkspaceSelection:"):
    print(declaration(media, name))
extend("Jobs", media, "private func run(", "private func publish(", "private struct VideoGeometry",
       "private struct VideoMetadata", "private func loadVideoMetadata(", "private func runAsync<",
       "private func awaitResult<", "private func checkCancellation(")
extend("Card", view, "private func resultCard(", "private func batchSummary(",
       "private func batchSummaryText(", "private func resultSizeDelta(")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
