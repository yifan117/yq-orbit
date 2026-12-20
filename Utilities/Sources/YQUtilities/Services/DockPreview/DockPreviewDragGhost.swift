// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Keep the drag surface and its fixed image dimensions together.

import AppKit

/// The translucent thumbnail that follows the pointer while a preview card is
/// dragged out of the panel. Only this stand-in moves during the drag; the real
/// window stays put until the pointer lifts, so a drag that is abandoned costs
/// the dragged app nothing.
///
/// Its top-left corner sits under the pointer, which is also where the real
/// window's top-left lands on drop — what the user aims with is what they get.
///
/// Main thread only, like the rest of the panel it belongs to: every entry
/// point is a SwiftUI gesture callback or the session teardown that follows one.
final class DockPreviewDragGhost {
    static let shared = DockPreviewDragGhost()

    private struct Drag {
        let surface: NSWindow
        let size: CGSize

        func place(at pointer: CGPoint) {
            let rect = CGRect(x: pointer.x, y: pointer.y - size.height,
                              width: size.width, height: size.height)
            surface.setFrame(rect, display: true)
        }
    }

    private var active: Drag?

    private static let scale: CGFloat = 0.22
    private static let opacity: CGFloat = 0.55

    private init() {}

    func begin(image: CGImage, at pointer: CGPoint) {
        end()

        let extent = CGSize(width: CGFloat(image.width) * Self.scale,
                            height: CGFloat(image.height) * Self.scale)
        guard min(extent.width, extent.height) >= 1 else { return }
        let drag = Drag(surface: makeSurface(image, size: extent), size: extent)
        active = drag
        drag.place(at: pointer)
        drag.surface.orderFrontRegardless()
    }

    private func makeSurface(_ image: CGImage, size: CGSize) -> NSWindow {
        let bounds = CGRect(origin: .zero, size: size)
        let ghost = NSWindow(contentRect: bounds, styleMask: .borderless,
                             backing: .buffered, defer: false)
        ghost.backgroundColor = .clear
        ghost.isOpaque = false
        ghost.hasShadow = true
        ghost.level = .popUpMenu
        ghost.ignoresMouseEvents = true
        ghost.animationBehavior = .none
        ghost.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let view = NSImageView(frame: bounds)
        view.imageScaling = .scaleAxesIndependently
        view.alphaValue = Self.opacity
        view.image = NSImage(cgImage: image, size: size)
        ghost.contentView = view
        return ghost
    }

    func move(to pointer: CGPoint) {
        active?.place(at: pointer)
    }

    func end() {
        let previous = active
        active = nil
        previous?.surface.orderOut(nil)
    }
}
