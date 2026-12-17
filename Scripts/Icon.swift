import AppKit

let directory = URL(fileURLWithPath: ".build/Orbit.iconset")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphics
    let c = graphics.cgContext
    c.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 86, y: 86, width: 852, height: 852), xRadius: 202, yRadius: 202)
    NSGradient(colors: [NSColor(calibratedRed: 0.21, green: 0.18, blue: 0.27, alpha: 1), .black])!
      .draw(in: tile, angle: -75)
    c.translateBy(x: 512, y: 512)
    c.rotate(by: .pi / 5)
    let peach = NSColor(calibratedRed: 1, green: 0.68, blue: 0.43, alpha: 1)
    let core = NSBezierPath(ovalIn: NSRect(x: -173, y: -173, width: 346, height: 346))
    NSGradient(colors: [.white, peach, .systemOrange])!.draw(in: core, angle: -90)
    let orbit = NSBezierPath(ovalIn: NSRect(x: -351, y: -121, width: 702, height: 242))
    orbit.lineWidth = 33
    NSColor.black.withAlphaComponent(0.42).setStroke()
    orbit.stroke()
    orbit.lineWidth = 19
    NSColor.white.setStroke()
    orbit.stroke()
    peach.setFill()
    NSBezierPath(ovalIn: NSRect(x: 244, y: 16, width: 100, height: 100)).fill()
    graphics.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: directory.appendingPathComponent(filename))
  }
}
