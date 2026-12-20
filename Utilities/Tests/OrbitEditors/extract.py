# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
"""Exercise app-only editor code with synthetic pointer events and a recording service double."""
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

ui = Path("Sources/YQUtilities/UI")
lane = ui / "Recorder/RecorderZoomLane.swift"
media = ui / "Media/MediaWorkspaceView.swift"
editor = ui / "Screenshot/ScreenshotEditorView.swift"
service = "Sources/YQUtilities/Services/Media/MediaService.swift"

print("import Foundation")
for option in ("Video", "GIF", "Text"):
    print(declaration(service, f"struct Media{option}Options:"))
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("enum RecorderZoomLane {")
print(declaration(str(lane), "    enum Kind {"))
print(declaration(str(lane), "    struct Item {"))
print("final class ZoomLaneView: Surface {")
source = lane.read_text()
# Use the actual interaction state and constants but omit AppKit tracking and drawing.
print(source[source.index("        weak var model:"):source.index("        override var isFlipped:")])
print(source[source.index("        // MARK: - Geometry"):source.index("        // MARK: - Mouse")])
for event in ("mouseDown", "mouseDragged", "mouseUp"):
    print(declaration(str(lane), f"        override func {event}(").replace("override func", "func"))
print("} }")
print("extension Export {")
for prefix in ("func run()", "func defaultOutputURL(", "var videoOptions:", "var gifOptions:"):
    print(declaration(str(media), "    private " + prefix).replace("private func", "func"))
print("}")
print("extension Canvas {")
for prefix in ("var contentPixelSize:", "func zoomFactor(", "func imagePoint(", "func cropLoupePosition("):
    print(declaration(str(editor), "    private " + prefix).replace("private func", "func"))
print("}")
print(Path("Tests/OrbitEditors/Checks.swift").read_text())
