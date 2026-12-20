// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit

enum OrbitDrawingRegressionTests {
    static func run(_ suite: TestSuite) {
        let canvas = CGContext(data: nil, width: 50, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(red: 0, green: 0.4, blue: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 50, height: 30))
        guard let input = canvas.makeImage(),
              let mosaic = ScreenshotRenderer.pixelatedImage(from: input, level: 3),
              let data = mosaic.dataProvider?.data else {
            suite.expect(false, "sample a solid RGB mosaic")
            return
        }
        let bytes = data as Data
        for y in 0..<mosaic.height {
            for x in 0..<mosaic.width {
                let i = y * mosaic.bytesPerRow + 4 * x
                let shift = Int(bytes[i + 1]) - 102
                suite.expect(abs(shift) <= 9 && Int(bytes[i]) == max(0, shift)
                             && Int(bytes[i + 2]) == min(255, 255 + shift) && bytes[i + 3] == 255,
                             "a mosaic pixel shares one bounded RGB shift and preserves opacity")
            }
        }
    }
}
