// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Canvas operations reimplemented by YQ Software Solutions, 20 December 2026.

import CoreGraphics
import Foundation

enum ScreenshotCanvasSupport {
    typealias Grip = ScreenshotSupport.Handle
    static let expansionGripReach: CGFloat = 10
    static let imageHandles = Grip.allCases

    enum Fill: Equatable {
        case transparent
        case color(red: Double, green: Double, blue: Double)

        static let white = Self.color(red: 1, green: 1, blue: 1)

        var cgColor: CGColor {
            guard case let .color(r, g, b) = self else { return .clear }
            return CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
    }

    static func validSize(_ size: CGSize) -> Bool {
        guard let columns = Int(exactly: size.width), columns > 0,
              let rows = Int(exactly: size.height), rows > 0 else { return false }
        return rows <= ScreenshotSupport.scrollingCaptureMaximumPixels / columns
    }

    // Each grip controls zero or one endpoint on each axis. A midpoint
    // leaves the corresponding interval unchanged.
    private struct Axis {
        let base: CGFloat
        let length: CGFloat
        let position: CGFloat

        var fixed: Bool { position == 0.5 }
        var anchor: CGFloat { position == 0 ? base + length : base }

        func projected(_ coordinate: CGFloat) -> CGFloat {
            if fixed { return length }
            return position == 0 ? anchor - coordinate : coordinate - anchor
        }

        func origin(for extent: CGFloat) -> CGFloat {
            position == 0 ? anchor - extent : base
        }
    }

    private struct Drag {
        let x: Axis
        let y: Axis

        init(_ grip: Grip, in box: CGRect) {
            let fractions = grip.position(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            x = Axis(base: box.minX, length: box.width, position: fractions.x)
            y = Axis(base: box.minY, length: box.height, position: fractions.y)
        }

        func frame(_ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x.origin(for: width), y: y.origin(for: height), width: width, height: height)
        }
    }

    static func expandedRect(size: CGSize, handle: Grip, point: CGPoint) -> CGRect? {
        guard point.x.isFinite, point.y.isFinite, validSize(size) else { return nil }
        let drag = Drag(handle, in: CGRect(origin: .zero, size: size))
        let proposed = drag.frame(max(size.width, drag.x.projected(point.x.rounded())),
                                  max(size.height, drag.y.projected(point.y.rounded())))
        return validSize(proposed.size) ? proposed : nil
    }

    static func resizedImageRect(_ rect: CGRect, handle: Grip, point: CGPoint) -> CGRect {
        let drag = Drag(handle, in: rect)
        let dx = drag.x.projected(point.x)
        let dy = drag.y.projected(point.y)
        if drag.x.fixed { return drag.frame(rect.width, max(1, dy)) }
        if drag.y.fixed { return drag.frame(max(1, dx), rect.height) }
        let aspect = rect.width / rect.height
        let extent = max(1, dx, aspect * dy)
        return drag.frame(extent, extent / aspect)
    }

    static func imageHandle(at point: CGPoint, rect: CGRect, tolerance: CGFloat) -> Grip? {
        let reach = min(max(2, rect.size.width / 4), max(2, rect.size.height / 4), tolerance)
        var nearest: Grip?
        var distance = CGFloat.infinity
        for grip in imageHandles {
            let centre = grip.position(in: rect)
            let dx = abs(centre.x - point.x)
            let dy = abs(centre.y - point.y)
            guard dx <= reach, dy <= reach else { continue }
            let candidate = hypot(dx, dy)
            if candidate < distance {
                nearest = grip
                distance = candidate
            }
        }
        return nearest
    }

    static func expansionHandle(at point: CGPoint, rect: CGRect, tolerance: CGFloat) -> Grip? {
        imageHandle(at: point, rect: rect, tolerance: tolerance)
    }

    static func fittedImageRect(_ image: CGImage, canvas: CGSize) -> CGRect {
        let source = CGSize(width: image.width, height: image.height)
        let factor = min(canvas.width / source.width, canvas.height / source.height, 1)
        let scaled = source.applying(CGAffineTransform(scaleX: factor, y: factor))
        let origin = CGPoint(x: floor(0.5 * (canvas.width - scaled.width)),
                             y: floor(0.5 * (canvas.height - scaled.height)))
        return CGRect(origin: origin, size: scaled)
    }

    static func expandedImage(_ image: CGImage, to rect: CGRect, fill: Fill) -> CGImage? {
        let source = CGSize(width: image.width, height: image.height)
        guard validSize(rect.size), rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.integral == rect, rect.contains(CGRect(origin: .zero, size: source)) else { return nil }
        let target = CGRect(origin: .zero, size: rect.size)
        guard let output = CGContext(
            data: nil, width: Int(target.width), height: Int(target.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // The editor addresses rows from the top. Copying the source replaces
        // even fully transparent pixels, leaving the fill only in the margins.
        output.setBlendMode(.copy)
        output.setFillColor(fill.cgColor)
        output.fill(target)
        output.interpolationQuality = .none
        output.translateBy(x: -rect.minX, y: rect.maxY - source.height)
        output.draw(image, in: CGRect(origin: .zero, size: source))
        return output.makeImage()
    }
}
