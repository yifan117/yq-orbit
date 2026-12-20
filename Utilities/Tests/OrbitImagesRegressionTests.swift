// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

enum OrbitImagesRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Host = ScreenshotCanvasModelTests.Host
        typealias Mark = ScreenshotSupport.Annotation
        let image = ScreenshotCanvasSupportTests.image(width: 160, height: 120)
        let editor = Host(image: image)
        let frame = CGRect(x: 20, y: 20, width: 100, height: 80)
        let box = Mark(tool: .rect, rect: frame)
        let layer = Mark(tool: .image, rect: frame)
        editor.annotations = [box, layer]
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let edge = CGPoint(x: frame.midX, y: frame.minY)
        suite.expect(editor.hitTest(centre) == layer.id &&
                     editor.hitTest(centre, includeShapeInteriors: false) == nil &&
                     editor.hitTest(edge, includeShapeInteriors: false) == box.id,
                     "creation taps pass through image layers and shape interiors to the first edge")
        editor.beginDrag(at: centre)
        for step in 1...5 {
            editor.continueDrag(to: CGPoint(x: centre.x + CGFloat(step) * 0.5, y: centre.y - 1.25))
        }
        editor.endDrag(at: CGPoint(x: centre.x + 2.5, y: centre.y - 1.25), isTap: false)
        suite.expect(editor.annotations.last?.rect == frame.offsetBy(dx: 3, dy: -1)
                     && editor.undoStack.count == 1, "a multi-event image move snaps from the original position once")
        editor.undo()
        suite.expect(editor.annotations == [box, layer], "one undo restores both the layer stack and geometry")

        let line = Mark(tool: .line, points: [CGPoint(x: 32, y: 42), CGPoint(x: 38, y: 42)])
        editor.annotations = [line]
        editor.selectedID = line.id
        let overlap = CGPoint(x: 37, y: 42)
        editor.beginDrag(at: overlap)
        editor.continueDrag(to: edge)
        editor.endDrag(at: edge, isTap: false)
        suite.expect(editor.annotations[0].points == [edge, line.points[1]] && !editor.canRedo,
                     "the first endpoint owns overlapping handles and a real edit invalidates redo")

        let crop = Host(image: image)
        crop.tool = .crop
        crop.cropDraft = CGRect(origin: .zero, size: crop.imageSize)
        crop.beginDrag(at: centre)
        crop.continueDrag(to: CGPoint(x: 35, y: 32))
        crop.endDrag(at: centre, isTap: true)
        suite.expect(crop.cropDraft?.size == crop.imageSize && !crop.canUndo,
                     "a tiny screen-space tap restores the previous crop after a preview")
        crop.annotations = [line]
        crop.textRuns = [frame]
        crop.cropDraft = frame
        crop.applyCrop()
        suite.expect(crop.annotations.first?.points.first == CGPoint(x: 12, y: 22)
                     && crop.textRuns == [CGRect(origin: .zero, size: frame.size)],
                     "crop translates line endpoints and existing privacy masks together")
        crop.undo()
        crop.redo()
        suite.expect(crop.baseImage.width == 100 && crop.textRuns == nil &&
                     crop.carriedRuns[ObjectIdentifier(crop.baseImage)]?.first?.size == frame.size,
                     "redo preserves the crop's masks while recognition is pending")

        let history = Host(image: image)
        let savedBudget = Host.undoByteBudget
        defer { Host.undoByteBudget = savedBudget }
        Host.undoByteBudget = 0
        history.undoStack = [(image, [box]), (image, [line])]
        history.annotations = [layer]
        history.undo()
        suite.expect(!history.canUndo && history.redoStack.last?.annotations == [layer],
                     "an oversized undo keeps its inverse even at equal stack depth")
        history.redoStack.insert((image, [box]), at: 0)
        history.redo()
        suite.expect(!history.canRedo && history.undoStack.last?.annotations == [line],
                     "redo breaks an equal-depth budget tie in favour of undo")
    }
}
