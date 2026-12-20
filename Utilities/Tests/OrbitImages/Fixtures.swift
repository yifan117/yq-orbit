// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit
import Carbon.HIToolbox

// @suite

enum ScreenshotSupport {
    // @support
}

struct NSEvent {
    var keyCode: UInt16
    var modifierFlags: AppKit.NSEvent.ModifierFlags
}

class Surface {
    var forwarded = 0
    func keyDown(with event: NSEvent) { forwarded += 1 }
}

final class Pin: Surface {
    var frame = CGRect(x: 50, y: 50, width: 100, height: 100)
    var copies = 0, closes = 0
    func copyImage() { copies += 1 }
    func closePin() { closes += 1 }
    func setFrameOrigin(_ point: CGPoint) { frame.origin = point }

    // @keyboard
}

final class Loupe {
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
    var label = CGRect.zero
    var sample = CGPoint.zero
    func drawLoupeInfo(_ context: CGContext, in rect: CGRect, image: CGImage, pixelPoint: CGPoint) {
        label = rect
        sample = pixelPoint
    }

    // @drawing

    func check(_ suite: TestSuite) {
        func canvas(_ side: Int) -> CGContext {
            CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        let source = canvas(40)
        for row in 0..<40 {
            source.setFillColor(CGColor(red: CGFloat(row) / 40, green: 0, blue: 1, alpha: 1))
            source.fill(CGRect(x: 0, y: row, width: 40, height: 1))
        }
        let image = source.makeImage()!
        for zoom: CGFloat in [0.5, 1, 4] {
            for point in [CGPoint.zero, CGPoint(x: 200, y: 200), CGPoint(x: 400, y: 400)] {
                let context = canvas(400)
                let initial = context.ctm
                drawCaptureLoupe(context, image: image, near: point, zoom: zoom)
                suite.expect(context.ctm == initial, "drawing the magnifier restores the view transform")
                suite.expect(sample == CGPoint(x: point.x / 10, y: point.y / 10),
                             "the readout receives the source pixel under the pointer")
                suite.expect(bounds.insetBy(dx: 8, dy: 8).contains(label) && label.size == CGSize(width: 132, height: 24),
                             "the loupe readout stays on the display even at a corner")
                let centre = CGPoint(x: label.midX, y: label.minY - 6 - 66)
                let index = (399 - Int(centre.y)) * context.bytesPerRow + 4 * Int(centre.x)
                let pixel = context.data!.assumingMemoryBound(to: UInt8.self) + index
                suite.expect(pixel[3] == 255, "the magnified image fills the centre of the lens")
            }
        }
    }
}

let suite = TestSuite()
let pin = Pin()
func press(_ key: Int, _ flags: AppKit.NSEvent.ModifierFlags = []) {
    pin.keyDown(with: NSEvent(keyCode: UInt16(key), modifierFlags: flags))
}
press(kVK_RightArrow)
press(kVK_DownArrow, .shift)
suite.expect(pin.frame.origin == CGPoint(x: 51, y: 38), "Shift changes the nudge distance to twelve")
press(kVK_UpArrow, [.shift, .option])
press(kVK_LeftArrow, .command)
suite.expect(pin.frame.origin == CGPoint(x: 50, y: 50), "modifiers other than Shift keep the nudge distance")
press(kVK_ANSI_W)
press(kVK_ANSI_C)
press(kVK_ANSI_C, [.command, .shift])
press(kVK_ANSI_W, .command)
press(kVK_Escape)
suite.expect(pin.copies == 1 && pin.closes == 2 && pin.forwarded == 2,
             "plain letters pass through while Command shortcuts and Escape act on the pin")
Loupe().check(suite)
suite.finish()
