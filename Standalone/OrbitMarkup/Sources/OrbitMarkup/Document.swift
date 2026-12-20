// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

enum Tool: String, CaseIterable {
    case select = "Select"
    case highlight = "Highlight"
    case outline = "Outline"
    case redact = "Redact"

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .highlight: "highlighter"
        case .outline: "rectangle"
        case .redact: "rectangle.fill"
        }
    }
}

struct Mark: Identifiable, Equatable {
    let id = UUID()
    var tool: Tool
    var rect: CGRect

    // Points are in upright image pixels with the origin at top left.
    var corners: [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
    }

    static func box(_ a: CGPoint, _ b: CGPoint, in size: CGSize) -> CGRect {
        let box = CGRect(
            x: min(a.x, b.x), y: min(a.y, b.y),
            width: abs(a.x - b.x), height: abs(a.y - b.y))
        return box.integral.intersection(CGRect(origin: .zero, size: size))
    }

    func translated(dx: CGFloat, dy: CGFloat, in size: CGSize) -> CGRect {
        CGRect(
            x: min(max(0, rect.minX + dx.rounded()), size.width - rect.width),
            y: min(max(0, rect.minY + dy.rounded()), size.height - rect.height),
            width: rect.width, height: rect.height)
    }

    // Draw in a top-left coordinate system. Redactions always cover other marks.
    static func paint(_ marks: [Mark], in context: CGContext) {
        context.saveGState()
        context.setShouldAntialias(false)
        for mark in marks where mark.tool != .redact {
            let rect = mark.rect
            switch mark.tool {
            case .highlight:
                context.setFillColor(red: 1, green: 0.69, blue: 0.06, alpha: 0.48)
                context.fill(rect)
            case .outline:
                let width = min(4, floor(min(rect.width, rect.height) / 2))
                context.setStrokeColor(red: 0.93, green: 0.32, blue: 0.14, alpha: 1)
                context.setLineWidth(max(1, width))
                if width < 1 {
                    context.setFillColor(red: 0.93, green: 0.32, blue: 0.14, alpha: 1)
                    context.fill(rect)
                } else {
                    context.stroke(rect.insetBy(dx: width / 2, dy: width / 2))
                }
            default: break
            }
        }
        context.setBlendMode(.copy)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for mark in marks where mark.tool == .redact { context.fill(mark.rect) }
        context.restoreGState()
    }
}

struct History {
    private(set) var marks = [Mark]()
    private var saved = [Mark]()
    private var past = [[Mark]]()
    private var future = [[Mark]]()
    var dirty: Bool { saved != marks }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func commit(_ next: [Mark]) {
        guard next != marks else { return }
        past.append(marks)
        if past.count > 100 { past.removeFirst() }
        marks = next
        future.removeAll()
    }

    mutating func didExport() { saved = marks }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(marks)
        marks = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(marks)
        marks = next
    }
}
