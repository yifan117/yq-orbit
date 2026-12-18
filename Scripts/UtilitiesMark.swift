import AppKit

// The menu bar and tintable controls use the silhouette, without the Dock tile.
let brand = URL(fileURLWithPath: "Utilities/Resources/Brand", isDirectory: true)
let image = NSImage(contentsOf: brand.appendingPathComponent("Menu.svg"))!
let bitmap = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
  bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
image.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(
  to: brand.appendingPathComponent("logo.png"))
