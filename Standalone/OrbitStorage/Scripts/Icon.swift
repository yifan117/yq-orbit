// SPDX-License-Identifier: GPL-3.0-or-later
// Original artwork. Draw at every iconset scale without a window server.
import CoreGraphics
import Foundation
import ImageIO

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ value: UInt32) -> CGColor {
    let components = [16, 8, 0].map { CGFloat((value >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: components + [1])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        func tile(_ rect: CGRect, _ radius: CGFloat, _ top: UInt32, _ bottom: UInt32) {
            context.saveGState()
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            let fill = CGGradient(colorsSpace: space, colors: [rgb(top), rgb(bottom)] as CFArray,
                                  locations: [0, 1])!
            context.drawLinearGradient(fill, start: CGPoint(x: rect.midX, y: rect.maxY),
                                       end: CGPoint(x: rect.midX, y: rect.minY), options: [])
            context.restoreGState()
        }
        tile(CGRect(x: 96, y: 96, width: 832, height: 832), 188, 0xffad60, 0xe65229)
        // A segmented dial rising out of a drive bay.
        context.setLineWidth(100)
        for (start, end, colour) in [(0.0, 0.32, 0x70382e as UInt32), (0.36, 0.64, 0xffdc98),
                                     (0.68, 1.0, 0xfff8ec)] {
            context.setStrokeColor(rgb(colour))
            context.addArc(center: CGPoint(x: 512, y: 480), radius: 248,
                           startAngle: start * .pi, endAngle: end * .pi, clockwise: false)
            context.strokePath()
        }
        tile(CGRect(x: 214, y: 254, width: 596, height: 169), 76, 0xfffef6, 0xffddba)
        tile(CGRect(x: 284, y: 320, width: 254, height: 38), 19, 0x902d18, 0xcc5527)
        tile(CGRect(x: 668, y: 309, width: 60, height: 60), 30, 0xff9230, 0xee481b)
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,
                                                  "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}

func chunk(_ type: String, _ bytes: Data) -> Data {
    var length = UInt32(bytes.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + bytes
}
var images = Data()
for (size, tags) in [(16, ["icp4", "ic11"]), (32, ["icp5", "ic12"]), (128, ["ic07", "ic13"]),
                     (256, ["ic08", "ic14"]), (512, ["ic09", "ic10"])] {
    for (index, tag) in tags.enumerated() {
        let name = "icon_\(size)x\(size)" + (index == 0 ? "" : "@2x") + ".png"
        let bytes = try Data(contentsOf: folder.appendingPathComponent(name))
        images.append(chunk(tag, bytes))
    }
}
let output = folder.deletingLastPathComponent().appendingPathComponent("Storage.icns")
try chunk("icns", images).write(to: output)
let source = CGImageSourceCreateWithURL(output as CFURL, nil)!
precondition(CGImageSourceGetCount(source) >= 5)
precondition(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
