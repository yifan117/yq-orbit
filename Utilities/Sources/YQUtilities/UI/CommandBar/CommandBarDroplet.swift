// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import AppKit
import QuartzCore

/// The drop that carries the Command Bar out of the Dynamic Island, in a
/// window of its own at the island's level. `CommandBarDropletMotion` works
/// out every frame once. Core Animation plays them, and the app only hears
/// when the drop has landed. The companion rides inside, live.
final class CommandBarDroplet {
    static let shared = CommandBarDroplet()

    private var panel: OverlayPanel?
    private let stage = CALayer()
    private let neck = CAShapeLayer()
    private let bead = CALayer()
    private let mascot = NotchMascotRig()
    private var generation = 0
    /// Where the last drop fell from, for the bar to rise back there.
    private var island: CGRect?
    /// A drop still on its way, before the bar shows.
    private var falling = false
    /// That drop's motion, where it plays and when it began, and what shows
    /// the bar, fading in over the seconds it is given.
    private var fall: (motion: CommandBarDropletMotion, edge: CGFloat, centerX: CGFloat, begin: CFTimeInterval)?
    private var reveal: ((TimeInterval) -> Void)?

    private init() {
        stage.isGeometryFlipped = true
        neck.fillColor = NSColor.black.cgColor
        bead.backgroundColor = NSColor(calibratedRed: 0.14, green: 0.10, blue: 0.09, alpha: 1).cgColor
        bead.borderColor = NSColor(calibratedRed: 1, green: 0.69, blue: 0.44, alpha: 0.52).cgColor
        bead.borderWidth = 1
        bead.cornerCurve = .continuous
        for layer in [stage, neck, bead] {
            layer.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "cornerRadius": NSNull(),
                             "opacity": NSNull(), "frame": NSNull()]
        }
        stage.addSublayer(neck)
        stage.addSublayer(bead)
        stage.addSublayer(mascot.root)
    }

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Lets the drop fall from `island` into the bar's frame `bar`, both on
    /// screen. `revealed` runs once it has opened into the field, for the bar
    /// itself to take its place, fading in over the seconds it is given.
    func drop(from island: CGRect, into bar: CGRect, look: NotchMascotLook,
              revealed: @escaping (TimeInterval) -> Void) {
        cancel()
        self.island = island
        // The companion goes into the drop, and the island rests without it.
        NotchService.shared.setMascotInBar(true)
        guard !Self.reducesMotion else { revealed(0); return }
        let current = generation
        falling = true
        let flight = Flight(.drop, island: island, bar: bar)
        let motion = flight.motion
        let begin = CACurrentMediaTime()
        fall = (motion, flight.edge, flight.centerX, begin)
        reveal = revealed
        prepare(in: flight.area, look: look, mood: .surprised)
        mascot.turn(to: .idle, at: begin + motion.landing)
        play(motion, edge: flight.edge, centerX: flight.centerX, begin: begin, completion: nil)
        // The bar takes over once the shape has all but arrived, and the
        // drop fades through the last of its swing on top of it.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.generation == current else { return }
            self.falling = false
            self.reveal = nil
            revealed(0)
            self.fadeOut(current)
        }
        let wait = CABasicAnimation(keyPath: "opacity")
        wait.fromValue = 1
        wait.toValue = 1
        wait.beginTime = begin
        wait.duration = max(0.01, motion.reveal)
        stage.add(wait, forKey: "reveal")
        CATransaction.commit()
    }

    /// Typing as the drop falls: the bar fades in at once with what is
    /// typed, and the rest of the fall plays under it as quickly and fades.
    func hurry() {
        guard falling, let fall, let reveal else { return }
        generation += 1
        let current = generation
        falling = false
        self.reveal = nil
        // The bar shows now: the wait for it ends, and whatever waited finds a newer generation.
        stage.removeAnimation(forKey: "reveal")
        let now = CACurrentMediaTime()
        let length = CommandBarDropletMotion.hurriedReveal
        play(fall.motion.remainder(from: fall.motion.frameIndex(at: now - fall.begin), within: length),
             edge: fall.edge, centerX: fall.centerX, begin: now, completion: nil)
        reveal(length)
        fadeOut(current, duration: length)
        // The bar has a face of its own: the drop's leaves at once, so only one shows.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let leave = CABasicAnimation(keyPath: "opacity")
        leave.fromValue = 1
        leave.toValue = 0
        leave.duration = 0.05
        mascot.root.add(leave, forKey: "leave")
        mascot.root.opacity = 0
        CATransaction.commit()
        // On screen now, before the key's search runs on this turn of the main thread.
        CATransaction.flush()
    }

    /// Folds the bar at `bar` back into a drop that rises into the island.
    /// The bar's window is already gone. This draws its shape on the way.
    func retract(from bar: CGRect, look: NotchMascotLook, mood: NotchMascotMood) {
        // Closed before the bar showed, the drop rises back the way it fell.
        if falling, !Self.reducesMotion, rewind(homecoming: mood) { return }
        let unseen = falling
        cancel()
        guard !unseen, !Self.reducesMotion, let island = NotchService.shared.commandBarDropSource() ?? island else {
            NotchService.shared.setMascotInBar(false)
            return
        }
        let current = generation
        let flight = Flight(.retract, island: island, bar: bar)
        prepare(in: flight.area, look: look, mood: mood)
        play(flight.motion, edge: flight.edge, centerX: flight.centerX, begin: CACurrentMediaTime()) { [weak self] in
            guard let self, self.generation == current else { return }
            self.panel?.orderOut(nil)
            // Back in the island, it hops out to rest there again.
            NotchService.shared.setMascotInBar(false, homecoming: mood)
        }
    }

    // Both directions use the same field and mascot anchor in the flipped overlay.
    // Only the return flight needs room to fold the entire results list.
    private struct Flight {
        enum Direction { case drop, retract }

        let area: CGRect
        let edge = CommandBarDropletMotion.rootDepth
        let centerX: CGFloat
        let motion: CommandBarDropletMotion

        init(_ direction: Direction, island: CGRect, bar: CGRect) {
            let height = CommandBarView.fieldHeight
            let field = CGRect(x: bar.minX, y: bar.maxY - height, width: bar.width, height: height)
            area = CommandBarDroplet.area(island: island, reaching: direction == .drop ? field : bar)
            centerX = island.midX - area.minX

            let local = CommandBarDroplet.local(area)
            let input = local(field)
            let icon = CGPoint(x: input.minX + 16 + CommandBarDropletMotion.mascotSize / 2, y: input.midY)
            switch direction {
            case .drop:
                motion = .drop(edge: edge, centerX: centerX, field: input, icon: icon)
            case .retract:
                motion = .retract(edge: edge, centerX: centerX, bar: local(bar), field: input, icon: icon)
            }
        }
    }

    /// Stops whatever is falling or rising and takes the window away.
    func cancel() {
        generation += 1
        falling = false
        fall = nil
        reveal = nil
        for layer in [stage, neck, bead, mascot.root] { layer.removeAllAnimations() }
        panel?.orderOut(nil)
    }

    /// The falling drop goes back up the way it came, as motion of its own
    /// that ends inside the island, so nothing of the bar ever shows. The
    /// companion is home once it is there.
    private func rewind(homecoming mood: NotchMascotMood) -> Bool {
        guard let panel, panel.isVisible, let fall else { return false }
        generation += 1
        let current = generation
        falling = false
        reveal = nil
        // The bar will not show: the wait for it ends, and whatever waited finds a newer generation.
        stage.removeAnimation(forKey: "reveal")
        let now = CACurrentMediaTime()
        let back = fall.motion.rewound(from: fall.motion.frameIndex(at: now - fall.begin),
                                       within: CommandBarDropletMotion.rewindLength)
        play(back, edge: fall.edge, centerX: fall.centerX, begin: now) { [weak self] in
            guard let self, self.generation == current else { return }
            self.panel?.orderOut(nil)
            NotchService.shared.setMascotInBar(false, homecoming: mood)
        }
        return true
    }

    // MARK: Drawing

    /// The window spans the island's lower edge, a little inside it, down to
    /// below the bar, with room around for the spring to swing.
    private static func area(island: CGRect, reaching target: CGRect) -> CGRect {
        let margin: CGFloat = 28
        let minX = min(island.minX, target.minX) - margin
        let maxX = max(island.maxX, target.maxX) + margin
        let top = island.minY + CommandBarDropletMotion.rootDepth
        let bottom = target.minY - margin
        return CGRect(x: minX, y: bottom, width: maxX - minX, height: max(1, top - bottom))
    }

    /// Screen rectangles in the window's own points, from its top left.
    private static func local(_ area: CGRect) -> (CGRect) -> CGRect {
        { rect in CGRect(x: rect.minX - area.minX, y: area.maxY - rect.maxY, width: rect.width, height: rect.height) }
    }

    private func ensurePanel() -> OverlayPanel {
        if let panel { return panel }
        let panel = OverlayPanel(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // Level with the island, so the drop grows out of its edge.
        panel.level = NotchPanel.normalLevel
        panel.collectionBehavior = NotchPanel.overlayCollectionBehavior
        let view = NSView(frame: panel.contentLayoutRect)
        let root = CALayer()
        root.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        view.layer = root
        view.wantsLayer = true
        root.addSublayer(stage)
        panel.contentView = view
        self.panel = panel
        return panel
    }

    private func prepare(in area: CGRect, look: NotchMascotLook, mood: NotchMascotMood) {
        let panel = ensurePanel()
        panel.sharingType = NotchSupport.showsInCaptures() ? .readOnly : .none
        panel.setFrame(area, display: false)
        let scale = NSScreen.screens.first { $0.frame.intersects(area) }?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = CGRect(origin: .zero, size: area.size)
        stage.opacity = 1
        stage.contentsScale = scale
        neck.frame = stage.bounds
        neck.contentsScale = scale
        bead.contentsScale = scale
        mascot.configure(look: look, size: CommandBarDropletMotion.mascotSize, contentsScale: scale)
        mascot.reset(to: mood)
        mascot.root.opacity = 1
        CATransaction.commit()
        // Under the island: the drop grows out from behind its edge and rises
        // back behind it, as liquid it holds.
        NotchService.shared.orderBelowIsland(panel)
    }

    private func play(_ motion: CommandBarDropletMotion, edge: CGFloat, centerX: CGFloat, begin: CFTimeInterval,
                      completion: (() -> Void)?) {
        guard !motion.frames.isEmpty, motion.duration > 0 else { completion?(); return }
        let times = motion.keyTimes.map { NSNumber(value: $0) }
        let shift = NotchMascotGeometry.figureOffset(mascot.look) * mascot.size
        // Sample the geometry once per frame. The model layers and all six
        // animation tracks consume the very same values, including the final
        // offset of the companion's figure inside its bounding box.
        let samples = motion.frames.map { frame in
            (path: CommandBarDropletMotion.neckPath(frame, edge: edge, centerX: centerX),
             bounds: CGRect(origin: .zero, size: frame.bead.size),
             center: CGPoint(x: frame.bead.midX, y: frame.bead.midY),
             radius: frame.radius,
             figure: CGPoint(x: frame.mascot.x, y: frame.mascot.y - shift * frame.mascotScale),
             scale: CATransform3DMakeScale(frame.mascotScale, frame.mascotScale, 1))
        }
        guard let end = samples.last else { completion?(); return }
        func track(_ layer: CALayer, _ property: String, _ name: String, _ values: [Any]) {
            let keyframes = CAKeyframeAnimation(keyPath: property)
            keyframes.values = values
            keyframes.keyTimes = times
            keyframes.duration = motion.duration
            keyframes.beginTime = begin
            keyframes.calculationMode = .linear
            keyframes.fillMode = .backwards
            layer.add(keyframes, forKey: name)
        }
        CATransaction.begin()
        defer { CATransaction.commit() }
        CATransaction.setDisableActions(true)
        if let completion { CATransaction.setCompletionBlock(completion) }
        track(neck, "path", "drop", samples.map { $0.path })
        track(bead, "bounds", "dropBounds", samples.map { NSValue(rect: $0.bounds) })
        track(bead, "position", "dropPosition", samples.map { NSValue(point: $0.center) })
        track(bead, "cornerRadius", "dropRadius", samples.map { NSNumber(value: Double($0.radius)) })
        track(mascot.root, "position", "dropPosition", samples.map { NSValue(point: $0.figure) })
        track(mascot.root, "transform", "dropScale", samples.map { NSValue(caTransform3D: $0.scale) })
        neck.path = end.path
        bead.bounds = end.bounds
        bead.position = end.center
        bead.cornerRadius = end.radius
        mascot.root.position = end.figure
        mascot.root.transform = end.scale
    }

    /// The bar is in place under the drop, and the drop fades off it.
    private func fadeOut(_ current: Int, duration: TimeInterval = 0.14) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.generation == current else { return }
            self.panel?.orderOut(nil)
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        stage.add(fade, forKey: "fade")
        stage.opacity = 0
        CATransaction.commit()
    }
}
