// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Test synthetic cursor identities and region exclusions.

import AppKit

// No connection to the window server, live cursor reads or visible panels.
enum RecorderSupport {
    static let zoomAmountRange = 1.2...3.0
    struct Region { let windowID: CGWindowID? }
}

final class CaptureRegionGuide {
    var windowNumber: Int?
    func show(for region: RecorderSupport.Region) { windowNumber = 87 }
    func hide() { windowNumber = nil }
}

let indicator = RecorderIndicator(onPause: {}, onStop: {})
indicator.showRegionGuide(for: .init(windowID: 123))
precondition(indicator.excludedWindowNumbers.isEmpty)
indicator.showRegionGuide(for: .init(windowID: nil))
precondition(indicator.excludedWindowNumbers == [87])
indicator.hide()
precondition(indicator.excludedWindowNumbers.isEmpty)

let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let image = context.makeImage()!
let shapes = [UInt64(34), 9, 81].enumerated().map { index, id in
    (id: id, shape: RecorderCursorCatalog.Shape(image: image, size: CGSize(width: 4, height: 4),
                                                hotSpot: CGPoint(x: index, y: 1)))
}
let samples = (0..<5).map { RecorderMotion.Sample(time: Double($0), point: .zero, shapeIndex: 42,
                                                isPointerVisible: $0 != 2) }
let clicks = [RecorderMotion.Click(time: 2, isDown: true)]
let track = RecorderPointerTrack.packing(samples: samples, identities: [81, 999, 9, 34],
                                         clicks: clicks, catalog: shapes, systemScale: 1.5, displayScale: 2)
precondition(track.shapes.map { $0.hotSpot.x } == [0, 1, 2])
precondition(track.samples.map { $0.shapeIndex } == [2, 0, 1, 0, 0])
precondition(!track.samples[2].isPointerVisible && track.clicks == clicks)
precondition(track.systemScale == 1.5 && track.displayScale == 2)
precondition(RecorderPointerTrack.decoded(track.encoded()) == track)
print("OrbitEffects cursor packing and region exclusions passed")
