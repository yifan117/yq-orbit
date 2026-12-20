// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 20 December 2026.

import AppKit
import SwiftUI

private enum HUDBackdrop {
    static func plateOpacity(dark: Bool) -> Double { 0 }
}

@MainActor private struct Guide {
    let title = "Capture", subtitle = "Select an area"
    var requiresDraggedRegion = false, scrollingCaptureEnabled = false
    var offersScrollingCapture = true, offersRepeatLastRegion = true, loupeEnabled = false

    func check(_ suite: TestSuite, _ expected: [String]) {
        _ = standardGuide
        let hints = standardHints
        suite.expect(hints.map(\.key) == expected, "Guide keys should be \(expected)")
        suite.expect(Set(hints.map(\.icon)).count == hints.count, "Each visible hint has a unique SwiftUI identity")
    }
}

private struct ColorSamplerService {
    static let shared = ColorSamplerService()
    func formattedValue(_ color: NSColor) -> String? { "#FF0000" }
}

@MainActor private struct Loupe {
    let bounds = CGRect(x: 10, y: 0, width: 200, height: 150)
    var copiedValue: String?

    func loupePixelColor(in image: CGImage, at point: CGPoint) -> (color: NSColor?, point: CGPoint) {
        (NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), point)
    }

    func checkDrawing(_ suite: TestSuite) {
        guard let bitmap = CGContext(data: nil, width: 220, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = bitmap.makeImage() else {
            suite.expect(false, "A local bitmap is required for the readout")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        drawLoupeInfo(bitmap, in: CGRect(x: 10, y: 28, width: 200, height: 24), image: image, pixelPoint: .zero)
        let row = bitmap.data!.assumingMemoryBound(to: UInt8.self) + 40 * bitmap.bytesPerRow
        suite.expect(row[15 * 4 + 3] == 0 && row[17 * 4 + 3] > 0 && row[204 * 4 + 3] == 0,
                     "The actual readout paint stays inside both margins")
        suite.expect((20..<100).contains { row[$0 * 4] > 240 && row[$0 * 4 + 1] < 10 },
                     "The sampled red swatch is painted before the label")
    }

    mutating func check(_ suite: TestSuite) {
        let pixel = CGPoint(x: 3, y: 7)
        suite.expect(loupeLabel(value: nil, point: pixel) == "3, 7"
                     && loupeLabel(value: "", point: pixel) == "3, 7", "No blank prefix without a value")
        suite.expect(loupeLabel(value: "#FF0000", point: pixel) == "#FF0000   3, 7", "Color precedes coordinates")
        copiedValue = "#123456"
        suite.expect(loupeLabel(value: "#FF0000", point: pixel) == "✓ #123456"
                     && loupeLabel(value: nil, point: pixel) == "✓ #123456", "Copy confirmation survives pointer movement")

        let slot = CGRect(x: 60, y: 30, width: 100, height: 24)
        let plain = loupeLayout(in: slot, textSize: CGSize(width: 40, height: 12), showsSwatch: false)
        suite.expect(plain.bar == slot && plain.swatch == nil && plain.textOrigin == CGPoint(x: 90, y: 36),
                     "Coordinates alone are centered without a swatch gap")
        let expanded = loupeLayout(in: slot.offsetBy(dx: 80, dy: 0),
                                   textSize: CGSize(width: 90, height: 12), showsSwatch: true)
        suite.expect(expanded.bar == CGRect(x: 75, y: 30, width: 129, height: 24)
                     && expanded.swatch == CGRect(x: 85, y: 36, width: 12, height: 12)
                     && expanded.textOrigin == CGPoint(x: 104, y: 36),
                     "A long value shifts the entire group inside the right edge")
        let wide = loupeLayout(in: slot.offsetBy(dx: -80, dy: 0),
                               textSize: CGSize(width: 220, height: 12), showsSwatch: false)
        suite.expect(wide.bar.minX == 16 && wide.bar.maxX == 204 && wide.textOrigin.x == 0,
                     "Oversized copy feedback keeps both margins and centered text")
    }
}

@main private enum Regions {
    @MainActor static func main() {
        let suite = TestSuite()
        var guide = Guide()
        guide.check(suite, ["↩", "S", "Z", "R", "esc"])
        guide.requiresDraggedRegion = true
        guide.check(suite, ["S", "Z", "R", "esc"])
        guide.requiresDraggedRegion = false
        guide.scrollingCaptureEnabled = true
        guide.loupeEnabled = true
        guide.check(suite, ["S on", "Z on", "C", "R", "esc"])
        guide.scrollingCaptureEnabled = false
        guide.offersScrollingCapture = false
        guide.offersRepeatLastRegion = false
        guide.check(suite, ["↩", "Z on", "C", "esc"])
        var loupe = Loupe()
        loupe.checkDrawing(suite)
        loupe.check(suite)
        suite.finish()
    }
}
