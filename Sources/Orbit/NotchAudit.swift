#if DEBUG
  import SwiftUI

  // Simulate SwiftUI removing the contents one frame before AppKit shrinks
  // its host. Render only Orbit's own view, never the screen behind it.
  @MainActor func auditNotch() {
    var missed = 0
    var samples = 0
    for large in [false, true] {
      let state = OrbitState()
      state.notchWidth = 185
      if large {
        state.width = 760
        state.height = 540
      }
      let host = NSHostingView(
        rootView: IslandView(state: state, toggle: {}, quit: {}))
      host.sizingOptions = []
      host.safeAreaRegions = []
      let panel = OrbitPanel(wrapsCamera: true)
      panel.contentView = host
      panel.setFrameTopLeftPoint(.init(x: 50, y: 760))
      panel.orderFrontRegardless()
      func frame() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.008))
        host.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        let rect = host.bounds
        let rep = host.bitmapImageRepForCachingDisplay(in: rect)!
        host.cacheDisplay(in: rect, to: rep)
        samples += 1
        let y = Int(8 * CGFloat(rep.pixelsHigh) / rect.height)
        if (rep.colorAt(x: rep.pixelsWide / 2, y: y)?.alphaComponent ?? 0) < 0.98 {
          missed += 1
        }
      }
      for tab in Tab.allCases {
        state.tab = tab
        state.updateAvailable = large
        let compact = NSSize(width: state.notchWidth + 2 * NotchGeometry.wing, height: state.barHeight)
        panel.setContentSize(compact)
        state.hovering = true
        frame()
        state.hovering = false
        state.expanded = true
        panel.setContentSize(
          NSSize(width: state.panelSize.width, height: state.panelSize.height + state.barHeight))
        for _ in 0..<25 { frame() }
        if !large {
          state.expanded = false
          for _ in 0..<4 { frame() }
          state.expanded = true
          for _ in 0..<24 { frame() }
        }
        state.expanded = false
        for _ in 0..<55 {
          frame()
          if !state.panelMounted { break }
        }
        precondition(!state.panelMounted)
        frame()
        panel.setContentSize(compact)
        frame()
      }
      panel.orderOut(nil)
    }
    print("Notch samples: \(samples), missing camera cap: \(missed)")
    if missed > 0 { exit(1) }
  }
#endif
