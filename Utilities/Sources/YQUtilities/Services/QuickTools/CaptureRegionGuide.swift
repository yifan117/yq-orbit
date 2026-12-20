// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Precomputed the display-local cutout and mask for redraws.

import AppKit

/// Shared capture outline. It stays visible over the selected display while
/// allowing input through to the app, and callers exclude it from capture.
final class CaptureRegionGuide {
    private var panel: NSPanel?

    var windowNumber: Int? { panel?.windowNumber }

    /// Callers show the guide before preparing their capture filter so its
    /// window can be excluded from the resulting image or video.
    func show(for region: RecorderSupport.Region) {
        guard panel == nil,
              let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID })
        else { return }

        let canvas = CGRect(origin: .zero, size: screen.frame.size)
        let local = region.anchorRect.standardized.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let selection = canvas.intersection(local)
        guard selection.width >= 1, selection.height >= 1 else { return }

        let guide = RegionGuideView(frame: canvas, selection: selection)
        let panel = OverlayPanel(contentRect: screen.frame,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.contentView = guide
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                    .stationary, .ignoresCycle]
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private final class RegionGuideView: NSView {
        private let mask: CGPath
        private let border: CGRect

        init(frame frameRect: NSRect, selection: CGRect) {
            let path = CGMutablePath()
            path.addRects([frameRect, selection])
            mask = path
            border = selection.insetBy(dx: 1, dy: 1)
            super.init(frame: frameRect)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.beginPath()
            context.addPath(mask)
            context.setFillColor(CGColor(gray: 0, alpha: 0.3))
            context.fillPath(using: .evenOdd)
            context.setStrokeColor(CGColor(srgbRed: 0.18, green: 0.55, blue: 1, alpha: 0.95))
            context.stroke(border, width: 2)
        }
    }
}
