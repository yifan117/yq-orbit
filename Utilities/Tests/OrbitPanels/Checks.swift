// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 20 December 2026.

import Foundation
import CoreGraphics

struct NSEvent {
    enum Kind { case leftMouseDragged, leftMouseUp }
    static var mouseLocation = NSPoint.zero
    let locationInWindow: NSPoint
    let type: Kind
}

final class Window {
    var frame = NSRect(x: 25, y: 40, width: 400, height: 320)
    var movement = NSPoint.zero
    var finished = false
    func nextEvent(matching: [NSEvent.Kind]) -> NSEvent? {
        defer { finished = true }
        NSEvent.mouseLocation = movement
        return NSEvent(locationInWindow: movement, type: finished ? .leftMouseUp : .leftMouseDragged)
    }
    func setFrame(_ rect: NSRect, display: Bool, animate: Bool) { frame = rect }
}

class NSView {
    enum Cursor { case resizeLeftRight, resizeUpDown }
    var window: Window? = Window()
    var superview: NSView? { nil }
    var bounds = NSRect(x: 0, y: 0, width: 400, height: 320)
    var cursors: [NSRect] = []
    func addCursorRect(_ rect: NSRect, cursor: Cursor) { cursors.append(rect) }
    func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    func resetCursorRects() {}
    func convert(_ point: NSPoint, from: NSView?) -> NSPoint { point }
    func hitTest(_ point: NSPoint) -> NSView? { nil }
    func mouseDown(with event: NSEvent) {}
}

protocol Layout {}
struct ProposedViewSize {
    var width: CGFloat?
    static let unspecified = ProposedViewSize()
}
typealias Subviews = [Child]
final class Child {
    let size: CGSize
    var point: CGPoint?
    init(_ width: CGFloat, _ height: CGFloat) { size = CGSize(width: width, height: height) }
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { size }
    func place(at point: CGPoint, proposal: ProposedViewSize) { self.point = point }
}

let view = ResizeBorderOverlayView()
view.resetCursorRects()
precondition(view.cursors.count == 8)
precondition(view.hitTest(NSPoint(x: 7, y: 100)) == nil)
precondition(view.hitTest(NSPoint(x: 12, y: 12)) === view)
for (point, movement, expected) in [
    (NSPoint(x: 12, y: 12), NSPoint(x: 300, y: 150), NSRect(x: 145, y: 140, width: 280, height: 220)),
    (NSPoint(x: 398, y: 319), NSPoint(x: 18, y: -30), NSRect(x: 25, y: 40, width: 418, height: 290)),
    (NSPoint(x: 6, y: 50), NSPoint(x: -50, y: 10), NSRect(x: -25, y: 40, width: 450, height: 320))
] {
    let host = Window()
    host.movement = movement
    view.window = host
    NSEvent.mouseLocation = .zero
    view.mouseDown(with: NSEvent(locationInWindow: point, type: .leftMouseDragged))
    precondition(host.frame == expected)
}

var cache: Void = ()
let flow = FlowLayoutLite(spacing: 6)
let children = [Child(50, 11), Child(44, 22), Child(105, 15), Child(8, 19)]
let proposal = ProposedViewSize(width: 100)
let size = flow.sizeThatFits(proposal: proposal, subviews: children, cache: &cache)
precondition(size == CGSize(width: 100, height: 68))
flow.placeSubviews(in: CGRect(origin: CGPoint(x: 7, y: 9), size: size),
                   proposal: proposal, subviews: children, cache: &cache)
precondition(children.compactMap(\.point) == [CGPoint(x: 7, y: 9), CGPoint(x: 63, y: 9),
                                              CGPoint(x: 7, y: 37), CGPoint(x: 7, y: 58)])
let prefix = String(repeating: "x", count: 1_999)
precondition(Feedback.limit(prefix + "🧑🏽‍💻", fallback: "") == prefix)
precondition(Feedback.limit(prefix + "e\u{301}", fallback: "") == prefix)
precondition(Feedback.limit(prefix + "x!", fallback: "") == prefix + "x")
precondition(Feedback.limit("a" + String(repeating: "\u{301}", count: 2_000), fallback: "old") == "old")
print("Orbit panel geometry and text limits passed")
