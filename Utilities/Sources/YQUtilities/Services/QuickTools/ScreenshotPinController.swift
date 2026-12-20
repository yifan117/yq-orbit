// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Batched click-through recovery and centralised pin layout.
// Modified by YQ Software Solutions on 2026-12-20. Reworked pin movement and PNG save handling.

import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Floating pinned screenshots keep a capture visible while working.
/// Drag anywhere to move, resize from the edges keeping proportions, arrows
/// nudge, double click or Esc closes, right click offers copy, save, opacity
/// and click-through. A monitor exists only while a click-through pin needs
/// its Option-click escape hatch.
final class ScreenshotPinController {
    static let shared = ScreenshotPinController()

    private var pins: [ScreenshotPinWindow] = []
    private var escapeMonitor: Any?

    private init() {}

    var protectedWindowIDs: Set<CGWindowID> {
        pins.reduce(into: Set<CGWindowID>()) { ids, pin in
            guard pin.isVisible else { return }
            let number = pin.windowNumber
            if number > 0 { ids.insert(CGWindowID(number)) }
        }
    }

    func pin(image: CGImage, scale: CGFloat) {
        let window = ScreenshotPinWindow(image: image, scale: scale, controller: self)
        // Five slots, wrapping to the centre after the fourth offset.
        let offset = 26 * CGFloat(pins.count % 5)
        pins.append(window)
        window.setFrameOrigin(window.frame.offsetBy(dx: offset, dy: -offset).origin)
        window.orderFrontRegardless()
    }

    func closeAll() {
        for pin in pins {
            pin.orderOut(nil)
        }
        pins.removeAll()
        refreshEscapeMonitor()
    }

    fileprivate func remove(_ pin: ScreenshotPinWindow) {
        pins.removeAll { $0 === pin }
        refreshEscapeMonitor()
    }

    /// While any pin ignores clicks, a global monitor watches for
    /// Option-click inside it and restores interaction; without this a
    /// click-through pin could never be caught again.
    fileprivate func refreshEscapeMonitor() {
        guard pins.contains(where: \.ignoresMouseEvents) else {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            return
        }
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] click in
            guard click.modifierFlags.contains(.option), let self else { return }
            let point = NSEvent.mouseLocation
            for pin in self.pins where pin.ignoresMouseEvents && pin.frame.contains(point) {
                pin.ignoresMouseEvents = false
            }
            self.refreshEscapeMonitor()
        }
    }
}

/// One pinned capture.
private final class ScreenshotPinWindow: OverlayPanel {
    private let image: CGImage
    private let scale: CGFloat
    private unowned let controller: ScreenshotPinController
    private var strings: ScreenshotFeatureStrings {
        FeatureStrings.screenshot(L10n.shared.language)
    }

    init(image: CGImage, scale: CGFloat, controller: ScreenshotPinController) {
        self.image = image
        self.scale = scale
        self.controller = controller

        let rect = Self.initialFrame(for: image, scale: scale, screen: NSScreen.pointerVisibleFrame)
        super.init(contentRect: rect,
                   styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered,
                   defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        contentAspectRatio = CGSize(width: CGFloat(max(1, image.width)),
                                    height: CGFloat(max(1, image.height)))
        minSize = Self.minimum
        contentView = PinContentView(image: image, window: self)
    }

    private static let minimum = CGSize(width: 90, height: 60)

    private static func initialFrame(for image: CGImage, scale: CGFloat, screen: CGRect) -> CGRect {
        let width = CGFloat(image.width) / scale
        let height = CGFloat(image.height) / scale
        let limit = min(screen.width, screen.height) * 0.55
        let factor = min(1, limit / max(width, height, 1))
        let size = CGSize(width: max(minimum.width, width * factor),
                          height: max(minimum.height, height * factor))
        return CGRect(origin: CGPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2),
                      size: size)
    }

    override var canBecomeKey: Bool { true }

    // MARK: Actions

    func copyImage() {
        guard ScreenshotEditorController.copyImage(
            ScreenshotRenderer.Export(image: image, scale: scale),
            fileNamePrefix: strings.fileNamePrefix) else {
            NSSound.beep()
            return
        }
        QuickToolHUD.show(icon: "camera.viewfinder", message: strings.copiedHUD)
    }

    func saveImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ScreenshotSupport.fileName(
            prefix: strings.fileNamePrefix, date: Date())
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            self?.writePNG(to: destination)
        }
    }

    private func writePNG(to destination: URL) {
        guard let bytes = ScreenshotRenderer.pngData(from: image, scale: scale) else { return }
        do {
            try bytes.write(to: destination, options: .atomic)
        } catch {
            NSSound.beep()
        }
    }

    func setOpacity(_ value: CGFloat) {
        alphaValue = value
    }

    func setClickThrough(_ enabled: Bool) {
        ignoresMouseEvents = enabled
        controller.refreshEscapeMonitor()
    }

    func closePin() {
        orderOut(nil)
        controller.remove(self)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let key = Int(event.keyCode)
        let command = event.modifierFlags.contains(.command)
        if key == kVK_Escape || (command && key == kVK_ANSI_W) {
            closePin()
            return
        }
        if command && key == kVK_ANSI_C {
            copyImage()
            return
        }

        let distance: CGFloat = event.modifierFlags.contains(.shift) ? 12 : 1
        var destination = frame.origin
        switch key {
        case kVK_LeftArrow: destination.x -= distance
        case kVK_RightArrow: destination.x += distance
        case kVK_DownArrow: destination.y -= distance
        case kVK_UpArrow: destination.y += distance
        default:
            super.keyDown(with: event)
            return
        }
        setFrameOrigin(destination)
    }

    // MARK: Content

    private final class PinContentView: NSView {
        /// Weak for the same reason the capture surface is: closing a pin
        /// releases its window from inside this view's own event handling,
        /// so a menu item or a second click can arrive with the window gone.
        private weak var pinWindow: ScreenshotPinWindow?

        init(image: CGImage, window: ScreenshotPinWindow) {
            pinWindow = window
            super.init(frame: .zero)
            wantsLayer = true
            layer?.contents = image
            layer?.contentsGravity = .resizeAspect
            layer?.cornerRadius = 7
            layer?.masksToBounds = true
            layer?.borderWidth = 1
            layer?.borderColor = CGColor(gray: 0.5, alpha: 0.4)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        private var strings: ScreenshotFeatureStrings {
            FeatureStrings.screenshot(L10n.shared.language)
        }

        override func mouseDown(with event: NSEvent) {
            guard let pinWindow else { return }
            if event.clickCount == 2 {
                pinWindow.closePin()
                return
            }
            pinWindow.makeKey()
            super.mouseDown(with: event)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let pinWindow else { return nil }
            let menu = NSMenu()
            func action(_ title: String, _ selector: Selector, in parent: NSMenu) -> NSMenuItem {
                let item = parent.addItem(withTitle: title, action: selector, keyEquivalent: "")
                item.target = self
                return item
            }
            _ = action(strings.copyButton, #selector(menuCopy), in: menu)
            _ = action(strings.saveAsButton, #selector(menuSave), in: menu)
            menu.addItem(.separator())

            let opacityItem = NSMenuItem(title: strings.pinOpacity, action: nil, keyEquivalent: "")
            let opacityMenu = NSMenu()
            for percent in [100, 85, 70, 50] {
                let item = action("\(percent)%", #selector(menuOpacity(_:)), in: opacityMenu)
                item.representedObject = percent
                item.state = Int(pinWindow.alphaValue * 100) == percent ? .on : .off
            }
            opacityItem.submenu = opacityMenu
            menu.addItem(opacityItem)

            let toggle = action(strings.pinClickThrough, #selector(menuClickThrough), in: menu)
            toggle.state = pinWindow.ignoresMouseEvents ? .on : .off
            menu.addItem(.separator())
            _ = action(L10n.shared.s.menuClose, #selector(menuClose), in: menu)
            _ = action(strings.pinCloseAll, #selector(menuCloseAll), in: menu)
            return menu
        }

        @objc private func menuCopy() { pinWindow?.copyImage() }
        @objc private func menuSave() { pinWindow?.saveImage() }
        @objc private func menuClose() { pinWindow?.closePin() }
        @objc private func menuCloseAll() { ScreenshotPinController.shared.closeAll() }

        @objc private func menuOpacity(_ sender: NSMenuItem) {
            guard let pinWindow, let percent = sender.representedObject as? Int else { return }
            pinWindow.setOpacity(CGFloat(percent) / 100)
        }

        @objc private func menuClickThrough() {
            guard let pinWindow else { return }
            pinWindow.setClickThrough(!pinWindow.ignoresMouseEvents)
        }
    }
}
