import AppKit

struct NotchGeometry {
  static let wing: CGFloat = 49
  static let updateRow: CGFloat = 45

  static func menuWing(cutout: CGFloat, panelWidth: CGFloat) -> CGFloat {
    // The logo and its label must stay outside the camera, even on a scaled display.
    min(97, max(wing, floor((panelWidth - cutout) / 2) - 4))
  }
  static let bodyWidth: CGFloat = 404
  static let bodyHeight: CGFloat = 215

  let bounds: CGRect
  let center: CGFloat
  let top: CGFloat
  let cutoutWidth: CGFloat
  let height: CGFloat

  @MainActor init(screen: NSScreen) {
    self.init(
      frame: screen.frame, left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
      inset: screen.safeAreaInsets.top, menuHeight: NSStatusBar.system.thickness)
  }

  init(frame: CGRect, left: CGRect?, right: CGRect?, inset: CGFloat, menuHeight: CGFloat) {
    bounds = frame
    top = frame.maxY
    if let left, let right, right.minX > left.maxX, inset > 0 {
      center = (left.maxX + right.minX) / 2
      cutoutWidth = ceil(right.minX - left.maxX)
      height = inset
    } else {
      center = frame.midX
      cutoutWidth = 140
      height = menuHeight
    }
  }

  // Keep requested dimensions separate from the temporary fit on a smaller display.
  var panelLimit: CGSize {
    CGSize(
      width: max(1, 2 * min(center - bounds.minX, bounds.maxX - center) - 16),
      height: max(1, bounds.height - height - 10))
  }

  static func fit(_ size: CGSize, below anchor: CGRect, on bounds: CGRect, inset: CGFloat) -> CGRect
  {
    let w = min(size.width, max(1, bounds.width - 16))
    let top = bounds.maxY - inset - 4
    let h = min(size.height, max(1, top - bounds.minY - 8))
    let x = min(bounds.maxX - w - 8, max(bounds.minX + 8, anchor.midX - w / 2))
    return CGRect(x: floor(x), y: top - h, width: w, height: h)
  }

  func containsHeader(_ point: CGPoint) -> Bool {
    let header = frame(expanded: false).integral
    // CGRect.contains excludes the upper edge, where the cursor stops on screen.
    return point.x >= header.minX && point.x <= header.maxX
      && point.y >= header.minY && point.y <= header.maxY
  }

  func frame(expanded: Bool) -> CGRect {
    let w = expanded ? Self.bodyWidth : cutoutWidth + 2 * Self.wing
    let h = height + (expanded ? Self.bodyHeight : 0)
    return CGRect(x: center - w / 2, y: top - h, width: w, height: h)
  }
}
