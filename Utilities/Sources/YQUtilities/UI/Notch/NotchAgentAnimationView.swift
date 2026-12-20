// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: derive resting and moving layer poses from the same elapsed time.

import AppKit
import QuartzCore

/// Small decorative layers, stepped at a limited rate while they show.
/// Settings retains its view hierarchy when closed, so disappearance alone
/// cannot stop motion: observe the actual window's visibility as well.
final class NotchAgentAnimationView: NSView {
    private let artwork = CALayer()
    private var image: NSImage?
    private var tint: NSColor?
    private let dot = CAShapeLayer()
    private let ring = CAShapeLayer()
    private var isPulse = false
    private var size: CGFloat = 0
    private var animates = false
    private var visibilityObserver: NSObjectProtocol?
    private(set) var motionStart: CFTimeInterval = 0
    private lazy var clock = NotchDecorativeClock { [weak self] time in self?.step(at: time) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(artwork)
        layer?.addSublayer(dot)
        layer?.addSublayer(ring)
        ring.fillColor = nil
        ring.lineWidth = 1.25
        ring.lineCap = .round
        ring.strokeEnd = 0.82
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configureGlyph(image: NSImage?, size: CGFloat, tint: NSColor?, animates: Bool) {
        let changed = self.image !== image || self.size != size || self.tint != tint || isPulse
        isPulse = false
        self.image = image
        self.tint = tint
        self.size = size
        self.animates = animates
        if changed { renderArtwork() }
        updateLayers()
    }

    func configurePulse(size: CGFloat, tint: NSColor, animates: Bool) {
        isPulse = true
        self.size = size
        self.animates = animates
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.fillColor = tint.cgColor
        ring.strokeColor = tint.cgColor
        CATransaction.commit()
        updateLayers()
    }

    func stop() {
        animates = false
        updateLayers()
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        visibilityObserver = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        visibilityObserver = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                   object: window, queue: .main) { [weak self] _ in
                self?.updateLayers()
            }
        }
        renderArtwork()
        updateLayers()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderArtwork()
    }

    /// Rasterize only when the mark, tint, size or display scale changes.
    /// The compositor reuses this small image for every animation frame.
    private func renderArtwork() {
        guard !isPulse, let image, size > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixels = max(1, Int(ceil(size * scale)))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        draw(image, into: context, side: CGFloat(pixels))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artwork.contents = bitmap.cgImage
        artwork.contentsScale = scale
        CATransaction.commit()
    }

    private func draw(_ image: NSImage, into context: NSGraphicsContext, side: CGFloat) {
        let natural = image.size
        let ratio = side / max(1, natural.width, natural.height)
        let fitted = CGSize(width: natural.width * ratio, height: natural.height * ratio)
        let area = CGRect(x: (side - fitted.width) / 2, y: (side - fitted.height) / 2,
                          width: fitted.width, height: fitted.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: area)
        guard let tint else { return }
        tint.setFill()
        area.fill(using: .sourceAtop)
    }

    override func viewDidHide() { super.viewDidHide(); updateLayers() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateLayers() }
    override func layout() { super.layout(); updateLayers() }

    var isMoving: Bool { clock.isRunning }

    private func updateLayers() {
        let visible = window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        let running = animates && visible && !isHiddenOrHasHiddenAncestor
        if running && !clock.isRunning { motionStart = CACurrentMediaTime() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let box = CGRect(origin: .zero, size: CGSize(width: size, height: size))
        for (layer, shown) in [(artwork, !isPulse), (dot, isPulse), (ring, isPulse && running)] {
            layer.isHidden = !shown
            layer.bounds = box
            layer.position = center
        }
        // Dot and ring share a single immutable outline, including on resize.
        if dot.path?.boundingBox != box || ring.path?.boundingBox != box {
            let outline = CGPath(ellipseIn: box, transform: nil)
            dot.path = outline
            ring.path = outline
        }
        show(at: running ? CACurrentMediaTime() : nil)
        CATransaction.commit()
        if running { clock.start(in: self) } else { clock.stop() }
    }

    /// The glyph grows and brightens and settles back, and the pulse's ring
    /// spreads from the dot as it fades, in the rhythm of the animations they
    /// replace. With no time, both rest.
    private func show(at time: CFTimeInterval?) {
        func pose(_ layer: CALayer, scale: Double = 1, opacity: Double) {
            layer.transform = CATransform3DMakeScale(scale, scale, 1)
            layer.opacity = Float(opacity)
        }
        switch (time, isPulse) {
        case (.some(let instant), true):
            let phase = NotchDecorativeClock.pulse(instant - motionStart, period: 1.6)
            pose(artwork, opacity: 1)
            pose(ring, scale: 1 + 0.9 * phase, opacity: 0.6 * (1 - phase))
        case (.some(let instant), false):
            let phase = NotchDecorativeClock.swing((instant - motionStart) / 1.2)
            pose(artwork, scale: 0.84 + 0.16 * phase, opacity: 0.7 + 0.3 * phase)
            pose(ring, opacity: 0)
        case (.none, _):
            pose(artwork, opacity: 1)
            pose(ring, opacity: 0)
        }
    }

    func step(at time: CFTimeInterval) {
        guard clock.isRunning else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        show(at: time)
        CATransaction.commit()
    }
}
