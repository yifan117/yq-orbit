import AppKit
import ImageIO
import UniformTypeIdentifiers

let product = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "Orbit"
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for scale in [1, 2] {
  let context = CGContext(
    data: nil, width: 620 * scale, height: 400 * scale, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  NSColor(srgbRed: 0.98, green: 0.976, blue: 0.965, alpha: 1).setFill()
  NSBezierPath(rect: NSRect(x: 0, y: 0, width: 620, height: 400)).fill()
  func text(_ value: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    (value as NSString).draw(in: NSRect(x: 20, y: y, width: 580, height: 44), withAttributes: [
      .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
      .paragraphStyle: paragraph,
    ])
  }
  let ink = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
  let muted = NSColor(srgbRed: 0.39, green: 0.38, blue: 0.36, alpha: 1)
  text("Install \(product)", y: 319, size: 30, weight: .semibold, color: ink)
  text("Drag \(product) to Applications to install.", y: 280, size: 16, weight: .regular, color: muted)
  text("When copying finishes, open \(product) from Applications.", y: 64, size: 13, weight: .regular, color: muted)
  NSColor(srgbRed: 0.91, green: 0.42, blue: 0.22, alpha: 1).setStroke()
  let arrow = NSBezierPath()
  arrow.lineWidth = 2.5
  arrow.lineCapStyle = .round
  arrow.move(to: NSPoint(x: 288, y: 196)); arrow.line(to: NSPoint(x: 332, y: 196))
  arrow.move(to: NSPoint(x: 322, y: 206)); arrow.line(to: NSPoint(x: 332, y: 196))
  arrow.line(to: NSPoint(x: 322, y: 186)); arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  let image = context.makeImage()!
  let suffix = scale == 1 ? "" : "@2x"
  let file = destination.appendingPathComponent("background\(suffix).png")
  let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(output, image, [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
  precondition(CGImageDestinationFinalize(output))
}
