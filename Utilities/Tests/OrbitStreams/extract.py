# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
"""Use production methods, substituting only the devices, queues and UI."""
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

rec = "Sources/YQUtilities/Services/Recorder/"
capture = rec + "RecorderCaptureEngine.swift"
support = rec + "RecorderSupport.swift"
tap = rec + "RecorderSystemAudioTap.swift"
service = rec + "ScreenRecorderService.swift"


def extend(name, path, *prefixes):
    print("extension " + name + " {")
    for prefix in prefixes:
        print(declaration(path, "    " + prefix))
    print("}")


print(Path("Tests/OrbitStreams/Fixtures.swift").read_text().replace(
    "    // INSERT INITIALIZER", declaration(tap, "    private init?(queue:")))
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(support, "struct RecorderCaptureLifecycle"))
print(declaration(capture, "enum RecorderFailure:"))
extend("Engine", capture, "func stream(_ stream: SCStream, didStopWithError", "private func endUnexpectedly(",
       "private static func failure(")
print("extension Mic {")
print(declaration(capture, "    func stop() async", scope="final class RecorderMicrophoneCapture:"))
print("}")
extend("MixerRender", "Sources/YQUtilities/Services/Audio/MixerRender.swift", "static func frames(")
extend("Tap", tap, "func start(synchronizingTo", "private static func destroy(",
       "private static func format(", "private static func sampleBuffer(", "private static func makeAudioSample(",
       "private static func withSamples(", "private func rebuildPipelineIfChanged(")

print("enum RecorderSupport {")
for line in Path(support).read_text().splitlines():
    if line.startswith(("    static let frameRates =", "    static let minimumFreeBytes")):
        print(line)
print("}")
extend("RecorderSupport", support, "struct Region:", "static func sanitizedFrameRate(",
       "static func canStart(", "static func shouldStopForDisk(", "static func elapsedLabel(",
       "static func pendingStartIsAuthorized(")
extend("Service", service, "func prepareForSelection()", "private func beginRecording(",
       "private func pendingStartIsAuthorized(", "func togglePause()", "private func checkDiskSpace()",
       "private func finishDiskCheck(")
print(Path("Tests/OrbitStreams/Checks.swift").read_text())

lifecycle = "Tests/RecorderSystemAudioTapLifecycleTests.swift"
print("enum RecorderSystemAudioTapLifecycleTests {")
print(declaration(lifecycle, "    final class Watch"))
print(declaration(lifecycle, "    class Fixture"))
print("final class Tap: Fixture, @unchecked Sendable {")
print(declaration(tap, "    private func rebuildPipelineIfChanged()").replace("private func", "func", 1))
print("} }")
