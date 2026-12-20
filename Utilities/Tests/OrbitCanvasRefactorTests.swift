// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

enum OrbitCanvasRefactorTests {
    static func run(_ suite: TestSuite) {
        typealias Canvas = ScreenshotCanvasSupport
        let limit = ScreenshotSupport.scrollingCaptureMaximumPixels
        suite.expect(Canvas.validSize(CGSize(width: limit, height: 1)),
                     "a single row may reach the pixel budget")
        for side: CGFloat in [0, -1, 1.5, .nan, .infinity, .greatestFiniteMagnitude, CGFloat(limit / 2 + 1)] {
            suite.expect(!Canvas.validSize(CGSize(width: 2, height: side)),
                         "reject invalid or oversized raster dimensions before allocation")
        }

        let base = CGSize(width: 13, height: 9)
        let box = CGRect(origin: .zero, size: base)
        let draft = Canvas.expandedRect(size: base, handle: .topRight, point: CGPoint(x: 15.5, y: -2.5))
        suite.expect(draft == CGRect(x: 0, y: -3, width: 16, height: 12),
                     "both edges expand to whole pixels at a half-pixel boundary")
        suite.expect(Canvas.expandedRect(size: base, handle: .left,
                                        point: CGPoint(x: -1, y: CGFloat.nan)) == nil,
                     "a nonfinite pointer never starts a resize")
        for grip in Canvas.imageHandles {
            let point = grip.position(in: box)
            let resized = Canvas.resizedImageRect(box, handle: grip, point: point)
            suite.expect(resized == box, "a stationary grip keeps the original bounds")
            for zoom: CGFloat in [0.5, 1, 2.5] {
                let tolerance = Canvas.expansionGripReach / zoom
                suite.expect(Canvas.imageHandle(at: point, rect: box, tolerance: tolerance) == grip
                             && Canvas.expansionHandle(at: point, rect: box, tolerance: tolerance) == grip,
                             "image and canvas agree on the active grip at every zoom")
            }
        }

        let image = ScreenshotCanvasSupportTests.image(width: 3, height: 2)
        let target = CGRect(x: -1, y: -2, width: 6, height: 5)
        suite.expect(Canvas.expandedImage(image, to: target.offsetBy(dx: 0.5, dy: 0), fill: .white) == nil,
                     "a fractional margin cannot resample the source")
        suite.expect(Canvas.expandedImage(image, to: CGRect(x: 1, y: 0, width: 6, height: 5), fill: .white) == nil,
                     "an expansion cannot silently crop the original")
        guard let output = Canvas.expandedImage(image, to: target, fill: .white) else {
            suite.expect(false, "expand a three by two image")
            return
        }
        for row in 0..<5 {
            for column in 0..<6 {
                let inside = (1...3).contains(column) && (2...3).contains(row)
                let expected: [UInt8] = inside
                    ? ScreenshotCanvasSupportTests.pixel(image, x: column - 1, y: row - 2)
                    : [255, 255, 255, 255]
                suite.expect(ScreenshotCanvasSupportTests.pixel(output, x: column, y: row) == expected,
                             "asymmetric padding preserves all source pixels and transparency")
            }
        }
    }
}
