// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Manage the panel and controls as a single presentation with synchronised button labels.

import AppKit
import QuartzCore

/// The small pill that shows recording time and keeps pause and stop reachable.
///
/// It floats instead of living in the menu bar on purpose: a menu bar that is
/// full drops the items that do not fit, and the one control that ends a
/// recording can never be the one that disappears. It is one of this app's own
/// windows, so the capture filter excludes it and it never shows up inside the
/// video.
final class RecorderIndicator {

    private struct Presentation {
        let panel: OverlayPanel
        let pill: PillView
    }

    private var visible: Presentation?
    private let regionGuide = CaptureRegionGuide()
    private let onPause: () -> Void
    private let onStop: () -> Void

    /// The window the capture has to leave out. Everything else this app puts
    /// on screen, the panel, the settings, the command bar, belongs in the
    /// recording: showing the app itself is a thing people record.
    var excludedWindowNumbers: [Int] {
        [visible?.panel.windowNumber, regionGuide.windowNumber].compactMap { number in
            guard let number, number > 0 else { return nil }
            return number
        }
    }

    init(onPause: @escaping () -> Void, onStop: @escaping () -> Void) {
        self.onPause = onPause
        self.onStop = onStop
    }

    func showRegionGuide(for region: RecorderSupport.Region) {
        guard region.windowID == nil else { return }
        regionGuide.show(for: region)
    }

    /// Shows the pill centered under the menu bar of the screen being
    /// recorded, so it sits where the eye already expects status.
    func show(on screen: NSScreen?,
              tooltip: String,
              pauseTooltip: String,
              resumeTooltip: String,
              stopTooltip: String) {
        guard visible == nil, let host = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let pill = PillView(tooltip: tooltip, pause: pauseTooltip, resume: resumeTooltip, stop: stopTooltip)
        pill.onPause = { [weak self] in self?.onPause() }
        pill.onStop = { [weak self] in self?.onStop() }

        let panel = OverlayPanel(contentRect: CGRect(origin: .zero, size: PillView.size),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.contentView = pill
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                    .stationary, .ignoresCycle]
        let frame = host.visibleFrame
        panel.setFrameOrigin(CGPoint(x: (frame.midX - PillView.size.width / 2).rounded(),
                                     y: (frame.maxY - PillView.size.height - 10).rounded()))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }

        visible = Presentation(panel: panel, pill: pill)
    }

    func update(elapsed: String) {
        visible?.pill.setTime(elapsed)
    }

    func update(paused: Bool) {
        visible?.pill.setPaused(paused)
    }

    func hide() {
        regionGuide.hide()
        // A subsequent show can already own a different panel by the time
        // the dismissal animation completes.
        guard let panel = visible?.panel else { return }
        visible = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }

    // MARK: - The pill

    private final class PillView: NSView {
        static let size = CGSize(width: 150, height: 32)

        var onPause: (() -> Void)?
        var onStop: (() -> Void)?
        private let pauseTooltip: String
        private let resumeTooltip: String

        private let dot = CALayer()
        private let label = NSTextField(labelWithString: "0:00")
        private let pauseButton = IndicatorButton()
        private let stopButton = IndicatorButton()

        init(tooltip: String, pause: String, resume: String, stop: String) {
            pauseTooltip = pause
            resumeTooltip = resume
            super.init(frame: CGRect(origin: .zero, size: Self.size))
            toolTip = tooltip
            wantsLayer = true

            dot.backgroundColor = NSColor.systemRed.cgColor
            dot.cornerRadius = 4
            dot.frame = CGRect(x: 12, y: (Self.size.height - 8) / 2, width: 8, height: 8)
            layer?.addSublayer(dot)

            label.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.frame = CGRect(x: 25, y: 6, width: 50, height: 18)
            addSubview(label)

            install(pauseButton, at: 82, action: #selector(pausePressed))
            install(stopButton, at: 116, action: #selector(stopPressed))
            stopButton.contentTintColor = .systemRed
            stopButton.present(symbol: "stop.fill", description: stop)
            setPaused(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        func setTime(_ text: String) {
            guard label.stringValue != text else { return }
            label.stringValue = text
        }

        func setPaused(_ paused: Bool) {
            pauseButton.present(symbol: paused ? "play.fill" : "pause.fill",
                                description: paused ? resumeTooltip : pauseTooltip)
            if paused {
                dot.removeAnimation(forKey: "pulse")
                dot.opacity = 0.4
            } else {
                dot.opacity = 1
                addPulse()
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let body = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = CGPath(roundedRect: body,
                              cornerWidth: body.height / 2,
                              cornerHeight: body.height / 2,
                              transform: nil)
            context.addPath(path)
            context.setFillColor(CGColor(gray: 0.12, alpha: 0.94))
            context.fillPath()
            context.addPath(path)
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
            context.setLineWidth(1)
            context.strokePath()

            context.move(to: CGPoint(x: 78.5, y: 8))
            context.addLine(to: CGPoint(x: 78.5, y: bounds.height - 8))
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.14))
            context.strokePath()
        }

        private func install(_ button: IndicatorButton, at x: CGFloat, action: Selector) {
            button.frame = CGRect(x: x, y: 3, width: 30, height: 26)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.contentTintColor = .white
            button.focusRingType = .none
            button.target = self
            button.action = action
            addSubview(button)
        }

        private func addPulse() {
            guard dot.animation(forKey: "pulse") == nil else { return }
            // Core Animation keeps the live state visible without waking the app.
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.28
            pulse.duration = 0.85
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.add(pulse, forKey: "pulse")
        }

        @objc private func pausePressed() { onPause?() }
        @objc private func stopPressed() { onStop?() }
    }

    private final class IndicatorButton: NSButton {
        private var hovering = false { didSet { needsDisplay = true } }

        func present(symbol: String, description: String) {
            let style = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(style)
            toolTip = description
            setAccessibilityLabel(description)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach { removeTrackingArea($0) }
            addTrackingArea(NSTrackingArea(rect: bounds,
                                           options: [.activeAlways, .mouseEnteredAndExited,
                                                     .inVisibleRect],
                                           owner: self))
        }

        override func draw(_ dirtyRect: NSRect) {
            if hovering || isHighlighted {
                NSColor.white.withAlphaComponent(isHighlighted ? 0.18 : 0.10).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                             xRadius: 8, yRadius: 8).fill()
            }
            super.draw(dirtyRect)
        }

        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
