// SPDX-License-Identifier: GPL-3.0-or-later
// Orbit Markup's icon, drawn in a 1024-unit square.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let path = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let width = points * scale
        let g = CGContext(
            data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let factor = CGFloat(width) / 1024
        g.scaleBy(x: factor, y: factor)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
            CGPath(
                roundedRect: CGRect(x: x, y: y, width: w, height: h),
                cornerWidth: r, cornerHeight: r, transform: nil)
        }
        func fill(_ path: CGPath, _ color: CGColor) {
            g.addPath(path)
            g.setFillColor(color)
            g.fillPath()
        }
        let white = CGColor(gray: 1, alpha: 1)
        let base = box(100, 100, 824, 824, 190)
        g.saveGState()
        g.setShadow(
            offset: CGSize(width: 0, height: -14 * factor), blur: 26 * factor,
            color: CGColor(gray: 0, alpha: 0.28))
        fill(base, white)
        g.restoreGState()
        g.addPath(base)
        g.clip()
        let gradient = CGGradient(
            colorSpace: space,
            colorComponents: [
                0.72, 0.56, 1, 1, 0.52, 0.32, 0.94, 1, 0.29, 0.15, 0.74, 1,
            ], locations: [0, 0.52, 1], count: 3)!
        g.drawLinearGradient(
            gradient, start: CGPoint(x: 280, y: 940), end: CGPoint(x: 690, y: 90),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.translateBy(x: 512, y: 512)
        g.rotate(by: 0.14)
        g.saveGState()
        g.setShadow(
            offset: CGSize(width: 0, height: -18 * factor), blur: 30 * factor,
            color: CGColor(red: 0.15, green: 0.03, blue: 0.43, alpha: 0.4))
        fill(box(-268, -217, 536, 434, 67), white)
        g.restoreGState()
        let violet = CGColor(red: 0.38, green: 0.21, blue: 0.8, alpha: 1)
        fill(box(-199, 45, 268, 102, 26), CGColor(red: 1, green: 0.78, blue: 0.25, alpha: 1))
        fill(box(-166, 77, 201, 38, 19), violet)
        fill(box(98, 77, 83, 38, 19), violet)
        fill(box(-182, -119, 364, 81, 21), CGColor(red: 0.12, green: 0.09, blue: 0.23, alpha: 1))
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        let dest = CGImageDestinationCreateWithURL(
            path.appendingPathComponent(name) as CFURL,
            UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, g.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}

// Use lossless PNG elements for each standard and Retina representation.
func element(_ name: String, payload: Data) -> Data {
    let length = UInt32(payload.count + 8).bigEndian
    return Data(name.utf8) + withUnsafeBytes(of: length) { Data($0) } + payload
}
var icons = Data()
for (size, normal, retina) in [
    (16, "icp4", "ic11"), (32, "icp5", "ic12"), (128, "ic07", "ic13"),
    (256, "ic08", "ic14"), (512, "ic09", "ic10"),
] {
    for (name, suffix) in [(normal, ""), (retina, "@2x")] {
        let file = path.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        icons.append(element(name, payload: try Data(contentsOf: file)))
    }
}
let output = URL(fileURLWithPath: CommandLine.arguments[2])
try element("icns", payload: icons).write(to: output)
guard let result = CGImageSourceCreateWithURL(output as CFURL, nil),
    CGImageSourceGetCount(result) == 10
else { fatalError("Unreadable icon") }
