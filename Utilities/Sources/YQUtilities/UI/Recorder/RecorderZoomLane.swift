// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rebuilt lane drag transitions, streaming snap selection and block drawing.

import AppKit
import SwiftUI

/// The lane where the zooms live: a block for each one, which can be added,
/// picked up, stretched from either end and thrown away.
///
/// One AppKit view rather than a stack of SwiftUI gestures, because eight
/// different things start with a mouse-down in the same thirty points of
/// height: create, select, move, two edge drags, duplicate. A single press
/// decides which of those this drag is and stays with that decision, which is
/// the only way the wrong one never fires. It is also what makes the pointer
/// change shape over an edge, and without that the handles are invisible.
struct RecorderZoomLane: NSViewRepresentable {
    /// Which lane this is. They behave identically on purpose: one set of
    /// gestures to learn, whatever kind of thing is on the rail.
    enum Kind {
        case zoom
        case text
        case image
        case blur
    }

    @ObservedObject var model: RecorderEditorModel
    let kind: Kind
    let emptyHint: String

    func makeNSView(context: Context) -> ZoomLaneView {
        let view = ZoomLaneView()
        view.model = model
        view.kind = kind
        view.emptyHint = emptyHint
        return view
    }

    func updateNSView(_ nsView: ZoomLaneView, context: Context) {
        nsView.model = model
        nsView.kind = kind
        nsView.emptyHint = emptyHint
        nsView.refresh()
    }

    /// One block on a lane, whatever it happens to be.
    struct Item {
        let id: UUID
        let start: Double
        let end: Double
        let label: String
        let glyph: String
    }

    final class ZoomLaneView: NSView {
        weak var model: RecorderEditorModel?
        var kind: Kind = .zoom
        var emptyHint = ""

        private var items: [Item] { model?.laneItems(kind) ?? [] }
        private var selectedID: UUID? { model?.laneSelection(kind) }

        private enum Interaction {
            case idle
            case empty
            case armed(UUID, origin: CGFloat, edge: RecorderTimeline.Edge?)
            case dragging(UUID, edge: RecorderTimeline.Edge?, offset: Double)
        }

        private var interaction: Interaction = .idle
        private var hoverX: CGFloat?
        private var tracking: NSTrackingArea?

        /// Wide enough to grab without looking, never so wide that a short
        /// block loses its body.
        private static let edgeHit: CGFloat = 11
        private static let snapPoints: CGFloat = 8
        private static let moveThreshold: CGFloat = 4
        private static let resizeThreshold: CGFloat = 3

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        func refresh() {
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds,
                                      options: [.activeInKeyWindow, .mouseEnteredAndExited,
                                                .mouseMoved, .cursorUpdate],
                                      owner: self)
            addTrackingArea(area)
            tracking = area
        }

        // MARK: - Geometry

        private var duration: Double { max(0.001, model?.duration ?? 1) }

        private func x(for time: Double) -> CGFloat {
            CGFloat(min(1, max(0, time / duration))) * bounds.width
        }

        private func time(for x: CGFloat) -> Double {
            guard bounds.width > 0 else { return 0 }
            return Double(min(1, max(0, x / bounds.width))) * duration
        }

        private func rect(for item: Item) -> CGRect {
            let start = x(for: item.start)
            let end = x(for: item.end)
            return CGRect(x: start, y: 2, width: max(6, end - start), height: bounds.height - 4)
        }

        private func segment(at point: CGPoint) -> (segment: Item, edge: RecorderTimeline.Edge?)? {
            // Earlier items have priority where the two-point hit areas overlap.
            for item in items {
                let box = rect(for: item)
                if !box.insetBy(dx: -2, dy: 0).contains(point) { continue }
                let reach = min(Self.edgeHit, box.width * 0.4)
                let body = (box.minX + reach)...(box.maxX - reach)
                switch point.x {
                case ...body.lowerBound: return (item, .start)
                case body.upperBound...: return (item, .end)
                default: return (item, nil)
                }
            }
            return nil
        }

        private func snapped(_ time: Double, ignoring id: UUID?) -> Double {
            guard let model else { return time }
            // A strict improvement preserves priority on ties. Visit candidates
            // directly so a long recording needs no temporary click array.
            var radius = Double(Self.snapPoints / max(1, bounds.width)) * duration
            var result = time
            func consider(_ candidate: Double) {
                let gap = abs(candidate - time)
                guard gap < radius else { return }
                result = candidate
                radius = gap
            }
            consider(0)
            consider(duration)
            consider(model.sourceTime)
            for click in model.pointerTrack.clicks where click.isDown { consider(click.time) }
            for item in items where item.id != id {
                consider(item.start)
                consider(item.end)
            }
            return result
        }

        // MARK: - Mouse

        override func cursorUpdate(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let hit = segment(at: point) {
                (hit.edge == nil ? NSCursor.openHand : NSCursor.resizeLeftRight).set()
            } else {
                NSCursor.arrow.set()
            }
        }

        override func mouseMoved(with event: NSEvent) {
            hoverX = convert(event.locationInWindow, from: nil).x
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            hoverX = nil
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let point = convert(event.locationInWindow, from: nil)
            if let hit = segment(at: point) {
                let id = hit.segment.id
                model?.selectLaneItem(kind, id: id)
                interaction = .armed(id, origin: point.x, edge: hit.edge)
            } else {
                interaction = .empty
            }
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let model else { return }
            let x = convert(event.locationInWindow, from: nil).x
            if case let .armed(id, origin, edge) = interaction {
                let threshold = edge == nil ? Self.moveThreshold : Self.resizeThreshold
                guard abs(x - origin) >= threshold,
                      let item = items.first(where: { $0.id == id }) else { return }
                let offset = edge == nil ? time(for: origin) - item.start : 0
                if edge == nil { NSCursor.closedHand.set() }
                interaction = .dragging(id, edge: edge, offset: offset)
            }

            // Apply the threshold-crossing event itself without replaying it.
            guard case let .dragging(id, edge, offset) = interaction else { return }
            let target = snapped(time(for: x) - offset, ignoring: id)
            if let edge {
                model.resizeLaneItem(kind, id: id, edge: edge, to: target)
            } else {
                model.moveLaneItem(kind, id: id, to: target)
            }
            needsDisplay = true
        }

        override func mouseUp(with event: NSEvent) {
            switch interaction {
            case .empty where selectedID != nil:
                model?.selectLaneItem(kind, id: nil)
            case .empty:
                let x = convert(event.locationInWindow, from: nil).x
                model?.addLaneItem(kind, at: snapped(time(for: x), ignoring: nil))
            case .dragging(_, edge: nil, offset: _):
                NSCursor.openHand.set()
            default:
                break
            }
            interaction = .idle
            model?.commitZoomEdit()
            needsDisplay = true
        }

        override func keyDown(with event: NSEvent) {
            switch Int(event.keyCode) {
            case 51, 117: // Delete, forward delete
                model?.removeSelectedLaneItem(kind)
            default:
                super.keyDown(with: event)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            guard let hit = segment(at: point) else { return nil }
            model?.selectLaneItem(kind, id: hit.segment.id)
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: FeatureStrings.recorder(L10n.shared.language).removeZoom,
                                    action: #selector(removeFromMenu),
                                    keyEquivalent: ""))
            menu.items.forEach { $0.target = self }
            return menu
        }

        @objc private func removeFromMenu() {
            model?.removeSelectedLaneItem(kind)
            needsDisplay = true
        }

        // MARK: - Drawing

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let radius: CGFloat = 6

            context.setFillColor(CGColor(gray: 1, alpha: 0.04))
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius,
                                   cornerHeight: radius, transform: nil))
            context.fillPath()

            let segments = items
            if segments.isEmpty {
                drawEmptyState(context, radius: radius)
                return
            }

            let accent: NSColor
            let ramp: Double
            switch kind {
            case .zoom: (accent, ramp) = (NSColor(UtilityStyle.peach), RecorderMotion.zoomRampIn)
            case .text: (accent, ramp) = (.systemPurple, RecorderTextOverlay.fade)
            case .image: (accent, ramp) = (.systemOrange, RecorderImageOverlay.fade)
            case .blur: (accent, ramp) = (.systemTeal, 0)
            }
            let selection = selectedID
            for item in segments {
                drawBlock(item, in: context, radius: radius, accent: accent,
                          ramp: ramp, selected: item.id == selection)
            }

            if let hoverX {
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
                context.setLineWidth(1)
                context.move(to: CGPoint(x: hoverX, y: 0))
                context.addLine(to: CGPoint(x: hoverX, y: bounds.height))
                context.strokePath()
            }
        }

        private func drawBlock(_ item: Item, in context: CGContext, radius: CGFloat,
                               accent: NSColor, ramp: Double, selected: Bool) {
            let box = rect(for: item)
            let contour = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setFillColor(accent.withAlphaComponent(0.22).cgColor)
            context.addPath(contour)
            context.fillPath()

            // The brighter portion follows the actual timing, even when a
            // short block was widened to give the pointer a usable target.
            let delay = min(ramp, (item.end - item.start) / 2)
            let start = x(for: item.start + delay)
            let end = x(for: item.end)
            if start < end {
                context.saveGState()
                context.addPath(contour)
                context.clip()
                context.setFillColor(accent.withAlphaComponent(0.16).cgColor)
                context.fill(CGRect(x: start, y: box.minY, width: end - start, height: box.height))
                context.restoreGState()
            }

            context.setLineWidth(selected ? 2 : 1)
            context.setStrokeColor(accent.withAlphaComponent(selected ? 1 : 0.65).cgColor)
            context.addPath(contour)
            context.strokePath()
            if box.width > 34 {
                for x in [box.minX + 3.5, box.maxX - 5.5] {
                    drawHandle(context, at: x, in: box, accent: accent)
                }
            }
            drawLabel(item, in: box)
        }

        private func drawHandle(_ context: CGContext,
                                at x: CGFloat,
                                in frame: CGRect,
                                accent: NSColor) {
            let bar = CGRect(x: x, y: frame.midY - frame.height * 0.18,
                             width: 2, height: frame.height * 0.36)
            context.setFillColor(accent.withAlphaComponent(0.9).cgColor)
            context.addPath(CGPath(roundedRect: bar, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            context.fillPath()
        }

        private func drawLabel(_ segment: Item, in frame: CGRect) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            ]
            let text = frame.width > 56 ? "\(segment.glyph) \(segment.label)" : segment.glyph
            let size = text.size(withAttributes: attributes)
            guard size.width + 10 <= frame.width else { return }
            text.draw(at: CGPoint(x: frame.midX - size.width / 2,
                                  y: frame.midY - size.height / 2),
                      withAttributes: attributes)
        }

        private func drawEmptyState(_ context: CGContext, radius: CGFloat) {
            context.saveGState()
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [5, 4])
            context.addPath(CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                   cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()
            context.restoreGState()

            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.4),
            ]
            let size = emptyHint.size(withAttributes: attributes)
            emptyHint.draw(at: CGPoint(x: bounds.midX - size.width / 2,
                                       y: bounds.midY - size.height / 2),
                           withAttributes: attributes)
        }
    }
}
