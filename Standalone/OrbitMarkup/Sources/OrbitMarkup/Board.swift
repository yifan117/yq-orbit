// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct Drag {
    enum Action {
        case create(Tool)
        case move(Mark)
        case resize(Mark, opposite: CGPoint)
    }
    let start: CGPoint
    let action: Action

    func result(at point: CGPoint, size: CGSize) -> Mark? {
        switch action {
        case .create(let tool):
            let rect = Mark.box(start, point, in: size)
            guard !rect.isEmpty else { return nil }
            return Mark(tool: tool, rect: rect)
        case .move(var mark):
            mark.rect = mark.translated(dx: point.x - start.x, dy: point.y - start.y, in: size)
            return mark
        case .resize(var mark, let opposite):
            let rect = Mark.box(opposite, point, in: size)
            if !rect.isEmpty { mark.rect = rect }
            return mark
        }
    }
}

struct Artwork: NSViewRepresentable {
    @ObservedObject var editor: Editor
    let file: ImageFile
    let zoom: CGFloat

    func makeNSView(context: Context) -> Board { Board() }
    func updateNSView(_ view: Board, context: Context) {
        if view.file?.pixels !== file.pixels || view.zoom != zoom { view.cancelOperation(nil) }
        view.file = file
        view.zoom = zoom
        view.editor = editor
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

final class Board: NSView {
    weak var editor: Editor?
    var file: ImageFile?
    var zoom: CGFloat = 1
    private var drag: Drag?
    private var draft: Mark?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: editor?.tool == .select ? .arrow : .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let file, let editor, let g = NSGraphicsContext.current?.cgContext else { return }
        g.saveGState()
        defer { g.restoreGState() }
        g.clip(to: bounds)
        let dirtyRect = dirtyRect.intersection(bounds)
        guard !dirtyRect.isEmpty else { return }
        g.setFillColor(NSColor(white: 0.98, alpha: 1).cgColor)
        g.fill(dirtyRect)
        g.setFillColor(NSColor(white: 0.91, alpha: 1).cgColor)
        for y in Int(dirtyRect.minY / 10)...Int(dirtyRect.maxY / 10) {
            for x in Int(dirtyRect.minX / 10)...Int(dirtyRect.maxX / 10) where (x + y) % 2 == 0 {
                g.fill(CGRect(x: x * 10, y: y * 10, width: 10, height: 10))
            }
        }
        g.scaleBy(x: zoom, y: zoom)
        g.saveGState()
        g.translateBy(x: 0, y: file.size.height)
        g.scaleBy(x: 1, y: -1)
        g.interpolationQuality = zoom >= 1 ? .none : .high
        g.draw(file.pixels, in: CGRect(origin: .zero, size: file.size))
        g.restoreGState()

        var marks = editor.history.marks
        if let draft {
            if let index = marks.firstIndex(where: { $0.id == draft.id }) {
                marks[index] = draft
            } else {
                marks.append(draft)
            }
        }
        Mark.paint(marks, in: g)
        if let selected = draft ?? editor.selected {
            g.setLineWidth(1.5 / zoom)
            g.setStrokeColor(NSColor.systemIndigo.cgColor)
            g.stroke(selected.rect.insetBy(dx: -1 / zoom, dy: -1 / zoom))
            g.setFillColor(NSColor.white.cgColor)
            for p in selected.corners {
                let handle = CGRect(origin: p, size: .zero).insetBy(dx: -4 / zoom, dy: -4 / zoom)
                g.fillEllipse(in: handle)
                g.strokeEllipse(in: handle)
            }
        }
    }

    func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x / zoom, y: p.y / zoom)
    }

    override func mouseDown(with event: NSEvent) {
        guard let editor, !editor.busy else { return }
        window?.makeFirstResponder(self)
        let p = point(event)
        if editor.tool != .select {
            editor.selection = nil
            drag = Drag(start: p, action: .create(editor.tool))
        } else if let selected = editor.selected,
            let index = selected.corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) * zoom <= 7 })
        {
            drag = Drag(start: p, action: .resize(selected, opposite: selected.corners[(index + 2) % 4]))
        } else {
            let hit =
                editor.history.marks.last { $0.tool == .redact && $0.rect.contains(p) }
                ?? editor.history.marks.last { $0.rect.contains(p) }
            editor.selection = hit?.id
            drag = hit.map { Drag(start: p, action: .move($0)) }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, let file else { return }
        autoscroll(with: event)
        draft = drag.result(at: point(event), size: file.size)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelOperation(nil) }
        guard draft != nil, let drag, let file, let editor, !editor.busy,
            let mark = drag.result(at: point(event), size: file.size)
        else { return }
        editor.put(mark)
    }

    override func cancelOperation(_ sender: Any?) {
        drag = nil
        draft = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        guard let editor, !editor.busy else { return }
        if event.keyCode == 53 {
            cancelOperation(nil)
            editor.selection = nil
            editor.tool = .select
        } else if event.keyCode == 51 || event.keyCode == 117 {
            cancelOperation(nil)
            editor.delete()
        } else if let selected = editor.selected, (123...126).contains(event.keyCode), let file {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var mark = selected
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 125 ? step : event.keyCode == 126 ? -step : 0
            mark.rect = selected.translated(dx: dx, dy: dy, in: file.size)
            editor.put(mark)
        } else {
            super.keyDown(with: event)
        }
    }
}
