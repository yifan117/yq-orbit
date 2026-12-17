import AppKit
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 320,
 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = graphics
let c = graphics.cgContext
c.translateBy(x: 160, y: 160)
c.rotate(by: .pi / 5)
NSColor.white.setStroke()
let ring = NSBezierPath(ovalIn: NSRect(x: -140, y: -58, width: 280, height: 116))
ring.lineWidth = 12; ring.stroke()
let core = NSBezierPath(ovalIn: NSRect(x: -66, y: -66, width: 132, height: 132))
core.lineWidth = 12; core.stroke()
NSColor.white.setFill()
NSBezierPath(ovalIn: NSRect(x: 98, y: 22, width: 32, height: 32)).fill()
graphics.flushGraphics()
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "Utilities/Resources/Brand/logo.png"))
