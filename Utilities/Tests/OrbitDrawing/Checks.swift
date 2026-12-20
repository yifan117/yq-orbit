// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit
import CoreImage

// @suite
enum ScreenshotSupport {
    // @support
}
enum ScreenshotRenderer {
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])
    // @renderer
}

enum NoiseFixture {
    // Simulate three successive random rows. The separate public
    // mosaic test uses the real system random source.
    static var rows: [[UInt8]] = [[0, 9, 18], [19, 28, 37], [18, 0, 255]]
    static func arc4random_buf(_ pointer: UnsafeMutableRawPointer, _ count: Int) {
        let row = rows.removeFirst()
        precondition(count == row.count)
        row.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: count) }
    }
    // @noise

    static func check(_ suite: TestSuite) {
        let context = CGContext(data: nil, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 16,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bytes = UnsafeMutableRawBufferPointer(start: context.data!, count: 48)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = 4
            bytes[i + 1] = 100
            bytes[i + 2] = 150
            bytes[i + 3] = 200
        }
        scrambleSamples(in: context)
        let down: [UInt8] = [0, 91, 141, 200]
        let same: [UInt8] = [4, 100, 150, 200]
        let up: [UInt8] = [13, 109, 159, 200]
        let last: [UInt8] = [3, 99, 149, 200]
        let expected = [down, same, up, same, down, same, up, same, up, down, last, same]
        suite.expect(rows.isEmpty && bytes.elementsEqual(expected.joined()),
                     "apply each row once, wrap random bytes, clamp dark channels and skip alpha and padding")
    }
}

@main
enum DrawingTests {
    static func main() {
        let suite = TestSuite()
        OrbitDrawingRegressionTests.run(suite)
        NoiseFixture.check(suite)
        suite.finish()
    }
}
