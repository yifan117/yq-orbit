# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
"""Build a single file so the probes can exercise private production methods."""
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

rec = "Sources/YQUtilities/Services/Recorder/"
ui = "Sources/YQUtilities/UI/Recorder/"
editor = rec + "RecorderEditorController.swift"
capture = rec + "RecorderCaptureEngine.swift"
timeline = rec + "RecorderTimeline.swift"
screen = rec + "ScreenRecorderService.swift"
support = rec + "RecorderSupport.swift"


def extend(target, path, *prefixes):
    print("extension " + target + " {")
    for prefix in prefixes:
        body = declaration(path, "    " + prefix)
        if target == "Copies":
            body = body.replace("FileManager.default", "FileManager.isolated")
        print(body)
    print("}")


print(Path("Tests/OrbitTimeline/Fixtures.swift").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("enum RecorderTimeline {")
for line in Path(timeline).read_text().splitlines():
    if line.startswith(("    static let minimumSegment:", "    static let addedSegmentLength:")):
        print(line)
print("}")
extend("RecorderTimeline", timeline, "struct ZoomSegment:", "static func slotForNewSegment(")
extend("Cursor", rec + "RecorderCursorCatalog.swift", "struct Shape", "private static func makeShape(")
extend("RecorderSupport", support, "static func commitExport(", "static func pendingStartIsAuthorized(")
extend("RecorderZoomLane", ui + "RecorderZoomLane.swift", "enum Kind")
extend("Editor", editor, "func selectLaneItem(", "func laneSelection(", "func selectZoom(",
       "private func documentDidChange(", "func savePreset(named name: String)")
extend("Stage", ui + "RecorderEditorView.swift", "private var stage:", "private func handleStageTap(")
print("extension Stage {")
print(declaration(ui + "RecorderEditorView.swift", "    private func zoomPicker(").replace("private func", "@ViewBuilder private func", 1))
print("}")
print(declaration(editor, "final class RecorderClipboardPublication:"))
extend("Copies", editor, "private func copyGIFAndDelete(", "private func copyDestination(",
       "private func removeExpiredCopies(", "func beginClipboardPublication()",
       "func completeClipboardPublication(")
extend("ScreenshotSupport", "Sources/YQUtilities/Services/QuickTools/ScreenshotSupport.swift",
       "static func uniqueFileName(")
extend("RecorderWriter", rec + "RecorderWriter.swift", "static func onMainRunLoop(")
extend("ClockHost", "Tests/ScreenshotCountdownTests.swift", "final class Clock")
extend("Service", screen, "private func pendingStartIsAuthorized(", "private func invalidatePendingStart(",
       "private func updateAudioFile(")
print("extension Service {")
print(declaration(screen, "    private func tickCountdown(")
      .replace("DispatchQueue.main.asyncAfter", "ClockHost.Clock.main.asyncAfter"))
print("}")
print(declaration(support, "struct RecorderCaptureLifecycle"))
extend("Stream", capture, "enum Kind", "func stream(_ stream: SCStream,\n", "private static func sampleKind(")
extend("Mic", capture, "func start(synchronizingTo", "private func startOnQueue(",
       "private func configureIfNeeded(", "private func connect(", "private static func microphoneOutput(")

print("extension Mic {")
print(declaration(capture, "    func stop() async", scope="final class RecorderMicrophoneCapture:"))
print("}")
# Use the same simulated HAL as the recorder lifecycle suite.
print("enum Routes {")
print(declaration("Tests/RecorderSystemAudioTapLifecycleTests.swift", "    enum RouteHAL"))
print(declaration(capture, "final class RecorderAudioDeviceWatch:")
      .replace("AudioObjectGetPropertyData(", "RouteHAL.read(")
      .replace("AudioObjectAddPropertyListenerBlock(", "RouteHAL.add(")
      .replace("AudioObjectRemovePropertyListenerBlock(", "RouteHAL.remove("))
print("}")
print(Path("Tests/OrbitTimeline/Checks.swift").read_text())
