// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: compose reaction and visit tracks from timed poses.

import AppKit
import QuartzCore
import SwiftUI

extension Notification.Name {
    /// A file is being dragged toward the island while it shows where to drop it.
    static let notchMascotDragMoved = Notification.Name("NotchMascotDragMoved")
    /// An activity takes the place of the companion resting in the closed island.
    static let notchMascotRestYields = Notification.Name("NotchMascotRestYields")
}

/// A one-off motion the companion plays over its face.
enum NotchMascotCue: Equatable {
    /// Results turned up: a hop with smiling eyes.
    case celebrate
    /// The eyes dart about, searching.
    case glance
    /// Something was typed: the eyes go to it for a moment, in shares of
    /// its size, then come back. Nil looks ahead again at once.
    case look(CGPoint?)
}

/// The companion, drawn with shape layers. Every motion is a Core Animation
/// animation: the app says where it goes once and the render server draws
/// the way there, with no timer or redraw in the app. Even the blinks chain
/// through Core Animation, each one starting from the end of the last.
/// `root` is its square, and its parent must lay out from the top, as a
/// flipped view does.
final class NotchMascotRig: NSObject {
    let root = CALayer()
    private(set) var look = NotchMascotLook.standard
    private(set) var size: CGFloat = 0
    private(set) var mood = NotchMascotMood.idle
    /// Whether it blinks now and then and, after a long rest, grows sleepy.
    private(set) var idles = false
    var reduceMotion = false

    private let hopper = CALayer()
    private let squasher = CALayer()
    private let tilter = CALayer()
    /// Where the eyes are drawn to beyond the face it keeps: the text being
    /// typed, or the pointer over the island.
    private let attention = CALayer()
    private let ears = CAShapeLayer()
    private let antenna = CAShapeLayer()
    private let bulb = CAShapeLayer()
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private let visor = CAShapeLayer()
    private let shine = CAShapeLayer()
    private let face = CALayer()
    private let leftEye = CAShapeLayer()
    private let rightEye = CAShapeLayer()
    private var blinks = 0
    /// It grew sleepy on its own after a long rest, rather than being shown
    /// so, and anything that happens wakes it.
    private var dozed = false
    /// When its eyes last went after something: a pointer, a drag or typing.
    private var attended: CFTimeInterval = -.infinity
    /// When the visit it plays is over, on the media clock.
    private var visitEnds: CFTimeInterval = 0
    private var blinkRelay: NotchMascotAnimationRelay?
    /// Blinks wait until a visit has gone by.
    private var blinksResume: CFTimeInterval = 0
    private var configured = false

    override init() {
        super.init()
        let tree: [(CALayer, [CALayer])] = [
            (root, [hopper]), (hopper, [squasher]), (squasher, [tilter]),
            (tilter, [ears, antenna, bulb, fill, visor, shine, attention]),
            (attention, [face]), (face, [leftEye, rightEye]),
        ]
        root.actions = Self.noActions
        fillMask.actions = Self.noActions
        fill.mask = fillMask
        for (parent, children) in tree {
            for child in children {
                child.actions = Self.noActions
                parent.addSublayer(child)
            }
        }
        shine.fillColor = NotchMascotColor.shine.cgColor
        visor.fillColor = NotchMascotColor.visor.cgColor
    }

    private static let noActions: [String: CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "transform": NSNull(), "path": NSNull(),
        "opacity": NSNull(), "hidden": NSNull(), "contents": NSNull(), "colors": NSNull(),
        "fillColor": NSNull(), "frame": NSNull(), "sublayers": NSNull(), "shadowColor": NSNull(),
        "shadowOpacity": NSNull(),
    ]

    // MARK: Look

    /// Draws the companion at `size` points with `look`. Nothing moves, and a
    /// new look at the same size cross-fades in, as a choice in Settings does.
    func configure(look: NotchMascotLook, size: CGFloat, contentsScale scale: CGFloat) {
        guard !configured || look != self.look || size != self.size || scale != root.contentsScale else { return }
        let restyled = configured && look != self.look && size == self.size && !reduceMotion
        configured = true
        self.look = look
        self.size = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if restyled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.24
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            tilter.add(fade, forKey: "look")
        }
        let box = CGRect(x: 0, y: 0, width: size, height: size)
        root.bounds = box
        for layer in [hopper, squasher, tilter, attention, face, ears, antenna, bulb, fill, fillMask, visor, shine] {
            layer.frame = box
            layer.contentsScale = scale
        }
        root.contentsScale = scale
        let robot = look.style == .robot
        let palette = look.palette
        fill.colors = [palette.light.cgColor, palette.shade.cgColor]
        visor.strokeColor = NSColor(UtilityStyle.peach).withAlphaComponent(0.55).cgColor
        visor.lineWidth = 0.75
        fill.startPoint = CGPoint(x: 0.5, y: 0)
        fill.endPoint = CGPoint(x: 0.5, y: 1)
        if robot {
            let parts = NotchMascotGeometry.robot(size: size)
            fillMask.path = parts.head
            ears.path = parts.ears
            antenna.path = parts.antenna
            bulb.path = parts.bulb
            visor.path = parts.visor
            ears.fillColor = palette.shade.cgColor
            antenna.fillColor = palette.shade.cgColor
            bulb.fillColor = (mood == .sleepy ? palette.shade : palette.light).cgColor
            bulb.shadowColor = palette.light.cgColor
            bulb.shadowRadius = max(0.8, size * 0.09)
            bulb.shadowOffset = .zero
        } else {
            fillMask.path = NotchMascotGeometry.body(look.shape, size: size)
        }
        for layer in [ears, antenna, bulb, visor] { layer.isHidden = !robot }
        shine.path = NotchMascotGeometry.shine(look.face, size: size)
        shine.isHidden = robot
        let side = size * 0.4
        for (eye, center) in [(leftEye, look.face.leftEye), (rightEye, look.face.rightEye)] {
            eye.frame = CGRect(x: center.x * size - side / 2, y: center.y * size - side / 2,
                               width: side, height: side)
            eye.contentsScale = scale
            eye.fillColor = (robot ? palette.light : NotchMascotColor.ink).cgColor
            eye.shadowOpacity = robot ? 0.9 : 0
            if robot {
                eye.shadowColor = palette.light.cgColor
                eye.shadowRadius = max(0.6, size * 0.04)
                eye.shadowOffset = .zero
            }
        }
        apply(mood.expression, animated: false)
    }

    // MARK: Faces

    func setMood(_ mood: NotchMascotMood, animated: Bool) {
        guard mood != self.mood else { return }
        let previous = self.mood
        self.mood = mood
        dozed = false
        let awake = mood != .sleepy
        if awake { blinks = 0 }

        let animateFace = animated && !reduceMotion
        apply(mood.expression, animated: animateFace)
        lightBulb(awake, animated: animateFace)
        defer { syncBlinking() }
        guard animateFace, size > 0 else { return }
        switch (previous, mood) {
        case (_, .surprised), (.sleepy, .idle): pop()
        case (_, .confused): wobble()
        case (_, .love): heartbeat()
        default: break
        }
    }

    private func eyePath(_ eye: NotchMascotEye, right: Bool) -> CGPath {
        let face = look.face
        let side = size * 0.4
        return NotchMascotGeometry.eye(eye, size: CGSize(width: face.eyeSize.width * size, height: face.eyeSize.height * size),
                                       center: CGPoint(x: side / 2, y: side / 2), right: right)
    }

    private func gazeTransform(_ gaze: CGPoint) -> CATransform3D {
        CATransform3DMakeTranslation(gaze.x * size, gaze.y * size, 0)
    }

    private func apply(_ expression: NotchMascotExpression, animated: Bool) {
        guard size > 0 else { return }
        let left = eyePath(expression.left, right: false)
        let right = eyePath(expression.right, right: true)
        let gaze = gazeTransform(expression.gaze)
        let tilt = CATransform3DMakeRotation(expression.tilt, 0, 0, 1)
        if animated {
            for (layer, path) in [(leftEye, left), (rightEye, right)] {
                let morph = CABasicAnimation(keyPath: "path")
                morph.fromValue = layer.presentation()?.path ?? layer.path
                morph.toValue = path
                morph.duration = 0.22
                morph.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
                layer.add(morph, forKey: "morph")
            }
            func spring(_ layer: CALayer, to target: CATransform3D, key: String,
                        damping: CGFloat, stiffness: CGFloat) {
                let motion = CASpringAnimation(keyPath: "transform")
                motion.fromValue = layer.presentation()?.transform ?? layer.transform
                motion.toValue = target
                motion.damping = damping
                motion.stiffness = stiffness
                motion.duration = motion.settlingDuration
                layer.add(motion, forKey: key)
            }
            spring(face, to: gaze, key: "gaze", damping: 16, stiffness: 260)
            spring(tilter, to: tilt, key: "tilt", damping: 12, stiffness: 200)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftEye.path = left
        rightEye.path = right
        face.transform = gaze
        tilter.transform = tilt
        CATransaction.commit()
    }

    /// Turns to `mood` at `time` on the media clock and keeps it there, for
    /// a face set ahead of a moment, such as a drop landing. The face it
    /// keeps on its own stays as it was.
    func turn(to mood: NotchMascotMood, at time: CFTimeInterval) {
        guard size > 0 else { return }
        func hold(_ layer: CALayer, _ property: String, _ start: Any, _ end: Any) {
            let change = CABasicAnimation(keyPath: property)
            change.duration = reduceMotion ? 0.01 : 0.22
            change.beginTime = time
            change.fillMode = .both
            change.isRemovedOnCompletion = false
            change.fromValue = start
            change.toValue = end
            layer.add(change, forKey: "turn")
        }
        let base = self.mood.expression
        let next = mood.expression
        hold(leftEye, "path", eyePath(base.left, right: false), eyePath(next.left, right: false))
        hold(rightEye, "path", eyePath(base.right, right: true), eyePath(next.right, right: true))
        func rotation(_ expression: NotchMascotExpression) -> NSValue {
            NSValue(caTransform3D: CATransform3DMakeRotation(expression.tilt, 0, 0, 1))
        }
        hold(face, "transform", NSValue(caTransform3D: gazeTransform(base.gaze)),
             NSValue(caTransform3D: gazeTransform(next.gaze)))
        hold(tilter, "transform", rotation(base), rotation(next))
    }

    /// Back to its own face at rest, with every motion taken off.
    func reset(to mood: NotchMascotMood) {
        stopBlinking()
        for layer in [root, hopper, squasher, tilter, attention, face, leftEye, rightEye] { layer.removeAllAnimations() }
        attention.transform = CATransform3DIdentity
        self.mood = mood
        blinks = 0
        dozed = false
        apply(mood.expression, animated: false)
    }

    // MARK: Attention

    /// Whether a stroll is moving it, with eyes for the way ahead.
    var isVisiting: Bool { root.animation(forKey: "visit") != nil && CACurrentMediaTime() < visitEnds }

    /// Whether a visit under way has it standing at `stand` just now, where
    /// ending the visit leaves it without a jump.
    func stands(at stand: CGPoint) -> Bool {
        guard let position = root.presentation()?.position else { return false }
        return abs(position.x - stand.x) < 0.5 && abs(position.y - stand.y) < 0.5
    }

    /// Ends a visit under way where it stands, and it blinks again.
    func endVisit() {
        for layer in [root, squasher, face] { layer.removeAnimation(forKey: "visit") }
        root.removeAnimation(forKey: "visitFade")
        blinksResume = CACurrentMediaTime()
        stopBlinking()
        syncBlinking()
    }

    /// Lets go of the last frame a visit that ended out of sight held, once
    /// the island has nothing more for it.
    func clearFinishedVisit() {
        guard root.animation(forKey: "visit") != nil, CACurrentMediaTime() >= visitEnds else { return }
        for layer in [root, squasher, face] { layer.removeAnimation(forKey: "visit") }
        root.removeAnimation(forKey: "visitFade")
    }
    /// It grew sleepy on its own after a long rest.
    var isDozing: Bool { dozed }

    /// Turns its eyes toward `target`, in shares of its size, on top of the
    /// face it keeps. With `hold`, they stay that long and come back, so
    /// keys typed in a row keep them there. Without it, they stay. Each turn
    /// starts where the eyes are, never where the last one meant to go.
    func attend(to target: CGPoint, hold: TimeInterval? = nil) {
        guard size > 0, !reduceMotion else { return }
        attended = CACurrentMediaTime()
        moveEyes(toward: gazeTransform(target), returnAfter: hold)
    }

    func lookAhead(after delay: TimeInterval = 0) {
        guard size > 0 else { return }
        moveEyes(toward: nil, returnAfter: delay)
    }

    private func moveEyes(toward target: CATransform3D?, returnAfter hold: TimeInterval?) {
        let current = attention.presentation()?.transform ?? attention.transform
        let rest = CATransform3DIdentity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        attention.transform = hold == nil ? (target ?? rest) : rest
        if target == nil && (reduceMotion || CATransform3DIsIdentity(current)) {
            attention.removeAnimation(forKey: "attention")
            return
        }

        let motion = CAKeyframeAnimation(keyPath: "transform")
        let settle = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
        var poses = [current]
        if let target { poses.append(target) }
        if let hold {
            let approach = target == nil ? 0.0 : 0.16
            let delay = max(0, hold)
            let duration = approach + delay + 0.34
            var times = [0.0]
            var easing: [CAMediaTimingFunction] = []
            if target != nil {
                times.append(approach / duration)
                easing.append(settle)
            }
            let release = target == nil ? delay : duration - 0.34
            times.append(contentsOf: [release / duration, 1])
            poses.append(contentsOf: [target ?? current, rest])
            easing.append(CAMediaTimingFunction(name: .linear))
            easing.append(CAMediaTimingFunction(name: .easeInEaseOut))
            motion.duration = duration
            motion.keyTimes = times.map { NSNumber(value: $0) }
            motion.timingFunctions = easing
        } else {
            motion.duration = 0.2
            motion.timingFunction = settle
        }
        motion.values = poses.map { NSValue(caTransform3D: $0) }
        attention.add(motion, forKey: "attention")
    }

    // MARK: Cues

    func play(_ cue: NotchMascotCue) {
        guard size > 0, !reduceMotion else {
            if cue == .celebrate, reduceMotion { flashFace(.happy, duration: 1) }
            return
        }
        switch cue {
        case .celebrate:
            hop(height: size * 0.28)
            flashFace(.happy, duration: 1)
        case .glance:
            let dart = curve("transform.translation.x", 0.42,
                             [(0, 0), (0.3, size * 0.07), (0.7, -size * 0.06), (1, 0)])
            dart.isAdditive = true
            dart.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            face.add(dart, forKey: "glance")
        case .look(let target):
            if let target { attend(to: target, hold: 0.9) } else { lookAhead() }
        }
    }

    // Pair each sample with its normalised time so a curve cannot get out
    // of step with its values. Some cues deliberately finish before 1.
    private typealias Sample = (time: Double, value: CGFloat)

    private func curve(_ property: String, _ duration: TimeInterval, _ samples: [Sample],
                       start: CFTimeInterval? = nil) -> CAKeyframeAnimation {
        let result = CAKeyframeAnimation(keyPath: property)
        result.duration = duration
        if let start { result.beginTime = start }
        result.keyTimes = samples.map { NSNumber(value: $0.time) }
        result.values = samples.map { $0.value }
        return result
    }

    private func compress(_ key: String, _ duration: TimeInterval, _ samples: [Sample],
                          start: CFTimeInterval? = nil, easing: [CAMediaTimingFunctionName] = []) {
        let motion = curve("transform", duration, samples, start: start)
        motion.values = samples.map { NSValue(caTransform3D: squashed($0.value)) }
        if !easing.isEmpty { motion.timingFunctions = easing.map { CAMediaTimingFunction(name: $0) } }
        squasher.add(motion, forKey: key)
    }

    private func jumps(_ duration: TimeInterval, _ heights: [Sample]) {
        let motion = curve("transform.translation.y", duration, heights)
        motion.isAdditive = true
        motion.timingFunctions = heights.indices.dropLast().map {
            CAMediaTimingFunction(name: $0.isMultiple(of: 2) ? .easeOut : .easeIn)
        }
        hopper.add(motion, forKey: "hop")
    }

    private func hop(height: CGFloat) {
        jumps(0.62, [(0, 0), (0.32, -height), (0.6, 0), (0.78, -height * 0.3), (1, 0)])
        compress("squash", 0.62, [(0, 0), (0.12, -0.12), (0.3, 0), (0.62, 0.14),
                                  (0.72, 0), (0.84, 0.06), (1, 0)])
    }

    /// The robot's antenna bulb goes dark while it sleeps and lights again as
    /// it wakes.
    private func lightBulb(_ lit: Bool, animated: Bool) {
        guard look.style == .robot else { return }
        let color = (lit ? look.palette.light : look.palette.shade).cgColor
        if animated {
            let fade = CABasicAnimation(keyPath: "fillColor")
            fade.fromValue = bulb.presentation()?.fillColor ?? bulb.fillColor
            fade.toValue = color
            fade.duration = lit ? 0.25 : 0.6
            bulb.add(fade, forKey: "light")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bulb.fillColor = color
        CATransaction.commit()
    }

    /// Lit already, the bulb shows dark a moment longer, then lights.
    private func relightBulb(after delay: TimeInterval) {
        guard look.style == .robot else { return }
        let dark = look.palette.shade.cgColor
        let light = CAKeyframeAnimation(keyPath: "fillColor")
        light.values = [dark, dark, look.palette.light.cgColor]
        light.keyTimes = [0, NSNumber(value: delay / (delay + 0.3)), 1]
        light.duration = delay + 0.3
        bulb.add(light, forKey: "light")
    }

    /// A reaction lights the robot's bulb up with a soft glow for as long as it plays.
    private func glowBulb(for duration: TimeInterval) {
        guard look.style == .robot else { return }
        let glow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        glow.values = [0, 1, 1, 0]
        glow.keyTimes = [0, 0.12, 0.7, 1]
        glow.duration = duration
        bulb.add(glow, forKey: "glow")
    }

    /// Positive flattens it on the ground, negative stretches it up, and its
    /// bottom stays where it was.
    private func squashed(_ amount: CGFloat) -> CATransform3D {
        let scaleX = 1 + amount * 0.8, scaleY = 1 - amount
        let bottom = size * 0.42
        return CATransform3DConcat(CATransform3DMakeScale(scaleX, scaleY, 1),
                                   CATransform3DMakeTranslation(0, bottom * (1 - scaleY), 0))
    }

    private func pop() {
        compress("pop", 0.34, [(0, 0), (0.35, -0.14), (0.7, 0.06), (1, 0)])
    }

    private func wobble() {
        let motion = curve("transform.rotation.z", 0.5, [(0, 0), (0.25, 0.12), (0.5, -0.1), (0.75, 0.06), (1, 0)])
        motion.isAdditive = true
        tilter.add(motion, forKey: "wobble")
    }

    private func animateEyes(_ key: String, _ animation: CAKeyframeAnimation) {
        leftEye.add(animation, forKey: key)
        rightEye.add(animation, forKey: key)
    }

    private func heartbeat(beginTime: CFTimeInterval? = nil) {
        animateEyes("heartbeat", curve("transform.scale", 0.7,
            [(0, 1), (0.2, 1.3), (0.45, 1), (0.65, 1.22), (1, 1)], start: beginTime))
    }

    private func stretch(beginTime: CFTimeInterval, duration: TimeInterval) {
        compress("stretch", duration, [(0, 0), (0.35, -0.12), (0.6, -0.12), (0.82, 0.05), (1, 0)],
                 start: beginTime, easing: [.easeOut, .linear, .easeIn, .easeOut])
    }

    // MARK: Reactions

    /// A short reaction to something the island saw happen, over the face it
    /// keeps. `lift` is how high a hop may take it where it stands. With
    /// Reduce Motion it only changes face.
    func react(_ reaction: NotchMascotReaction, lift: CGFloat) {
        guard size > 0 else { return }
        // Whatever it is, it wakes up for it.
        if dozed, reaction != .wakeUp { setMood(.idle, animated: !reduceMotion) }
        blinks = 0
        let now = CACurrentMediaTime()
        glowBulb(for: reaction.length)
        guard !reduceMotion else {
            switch reaction {
            case .celebrate, .wakeUp: flashFace(.happy, duration: 1)
            case .love: flashFace(.love, duration: 1.2)
            case .surprised, .flash: flashFace(.surprised, duration: 0.8)
            case .confused: flashFace(.confused, duration: 1.1)
            case .yawn, .hush: flashFace(.sleepy, duration: 1.1)
            case .perk, .bounce: flashFace(.alert, duration: 1)
            case .ready: flashFace(.determined, duration: 1)
            case .groove: flashFace(.happy, duration: 1.4)
            }
            return
        }
        switch reaction {
        case .celebrate:
            hop(height: lift)
            flashFace(.happy, duration: 1)
        case .love:
            flashFace(.love, duration: 1.4)
            heartbeat(beginTime: now + 0.22)
        case .surprised:
            flashFace(.surprised, duration: 0.9)
            hop(height: lift * 0.7)
        case .flash:
            // Squeezed shut, then wide open, as a camera's flash goes off.
            animateEyes("flashBlink", curve("transform.scale.y", 0.45,
                [(0, 1), (0.18, 0.06), (0.42, 0.06), (0.7, 1.18), (1, 1)]))
            pop()
            pauseBlinking(for: 0.5, from: nil)
        case .confused:
            flashFace(.confused, duration: 1.2)
            wobble()
        case .wakeUp:
            // Heavy eyes, a stretch, and a glad face. A robot's bulb lights
            // up again as it stretches.
            if dozed {
                setMood(.idle, animated: false)
                relightBulb(after: 0.35)
            }
            flashFace(.sleepy, duration: 0.7)
            stretch(beginTime: now + 0.35, duration: 0.6)
            flashFace(.happy, duration: 0.9, beginTime: now + 0.7, key: "flashAfter")
        case .yawn:
            flashFace(.sleepy, duration: 1.2)
            stretch(beginTime: now + 0.1, duration: 0.9)
        case .perk:
            flashFace(.alert, duration: 1)
            hop(height: lift * 0.55)
        case .bounce:
            // Time to go: two quick hops, the second lower, and a small
            // rebound, squashing as it lands and stretching to leave again.
            flashFace(.alert, duration: reaction.length)
            let height = max(1, lift * 0.6)
            jumps(0.95, [(0, 0), (0.14, -height), (0.32, 0), (0.46, -height * 0.7),
                         (0.63, 0), (0.75, -height * 0.15), (0.88, 0)])
            compress("squash", 0.95, [(0, 0), (0.04, -0.12), (0.14, 0), (0.32, 0.14), (0.36, -0.1),
                                      (0.46, 0), (0.63, 0.12), (0.7, 0), (0.8, 0.04), (0.88, 0)])
        case .hush:
            animateEyes("hush", curve("transform.scale.y", 0.95, [(0, 1), (0.22, 0.1), (0.78, 0.1), (1, 1)]))
            compress("duck", 0.95, [(0, 0), (0.25, 0.1), (0.7, 0.1), (0.88, -0.03), (1, 0)])
            pauseBlinking(for: 1, from: nil)
        case .ready:
            flashFace(.determined, duration: 1)
            compress("nod", 0.5, [(0, 0), (0.3, 0.1), (0.65, -0.06), (1, 0)], start: now + 0.12)
        case .groove:
            flashFace(.happy, duration: reaction.length)
            groove(duration: reaction.length, height: max(1, lift * 0.45))
        }
    }

    private func groove(duration: TimeInterval, height: CGFloat) {
        // One row per pose drives all three layers.
        typealias Pose = (time: Double, y: CGFloat, tilt: CGFloat, squeeze: CGFloat)
        var poses: [Pose] = [(0, 0, 0, 0)]
        for beat in 1...4 {
            let landing = Double(beat) / 4
            poses.append((landing - 0.125, -height, beat.isMultiple(of: 2) ? -0.11 : 0.11, -0.05))
            poses.append((landing, 0, 0, beat == 4 ? 0 : 0.07))
        }
        jumps(duration, poses.map { ($0.time, $0.y) })
        let lean = curve("transform.rotation.z", duration, poses.map { ($0.time, $0.tilt) })
        lean.isAdditive = true
        lean.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        tilter.add(lean, forKey: "wobble")
        compress("squash", duration, poses.map { ($0.time, $0.squeeze) })
    }

    /// Shows another face for a moment and comes back to its own, without
    /// changing the face it keeps.
    private func flashFace(_ mood: NotchMascotMood, duration: TimeInterval, beginTime: CFTimeInterval? = nil,
                           key: String = "flash") {
        let expression = mood.expression
        let own = self.mood.expression
        for (layer, eye, base, right) in [(leftEye, expression.left, own.left, false), (rightEye, expression.right, own.right, true)] {
            let face = CAKeyframeAnimation(keyPath: "path")
            let back = eyePath(base, right: right), to = eyePath(eye, right: right)
            // One shown now leaves from the eyes on screen, heavy from a doze
            // or shut mid-blink, rather than from its own face for a frame.
            let from = beginTime == nil ? layer.presentation()?.path ?? back : back
            face.values = [from, to, to, back]
            face.keyTimes = [0, 0.15, 0.85, 1]
            face.duration = duration
            if let beginTime { face.beginTime = beginTime }
            if reduceMotion { face.calculationMode = .discrete }
            layer.add(face, forKey: key)
        }
        pauseBlinking(for: duration, from: beginTime)
    }

    // MARK: Visits

    /// Plays a stroll that began at `start` on the media clock, from where it
    /// should be now. `baseline` is the height of its center in its parent.
    /// With Reduce Motion it does not walk, and greets at `stand` instead.
    /// `holdsEnd` keeps it where the visit ends, out of sight, until what
    /// comes next takes over: the timer that ends a visit can fire a frame
    /// late, and it stood in its place for that frame.
    func playVisit(_ path: NotchMascotPath, greeting: NotchMascotMood, baseline: CGFloat, stand: CGPoint,
                   start: CFTimeInterval, holdsEnd: Bool = false) {
        guard size > 0, path.duration > 0, path.x.count == path.keyTimes.count else { return }
        let now = CACurrentMediaTime()
        // One that already ended out of sight still holds its last frame
        // for a strip drawn after it, until the island moves on.
        guard now < start + path.duration || (holdsEnd && !reduceMotion) else { return }
        visitEnds = start + path.duration
        func track(_ property: String, _ values: [Any]) -> CAKeyframeAnimation {
            let motion = CAKeyframeAnimation(keyPath: property)
            motion.beginTime = start
            motion.duration = path.duration
            motion.values = values
            if !reduceMotion { motion.keyTimes = path.keyTimes.map { NSNumber(value: $0) } }
            return motion
        }

        if reduceMotion {
            let position = NSValue(point: stand)
            root.add(track("position", [position, position]), forKey: "visit")
            if root.position != stand {
                let continuing = path.x.first.map { abs($0 - stand.x) < 0.5 } ?? false
                let fade = track("opacity", [continuing ? 1 : 0, 1, 1, 0])
                fade.keyTimes = [0, 0.12, 0.88, 1]
                root.add(fade, forKey: "visitFade")
            }
        } else {
            let positions = zip(path.x, path.lift).map { NSValue(point: CGPoint(x: $0, y: baseline - $1)) }
            let route = track("position", positions)
            route.calculationMode = .linear
            if holdsEnd {
                route.isRemovedOnCompletion = false
                route.fillMode = .forwards
            }
            root.add(route, forKey: "visit")
            let shapes = path.squash.map { NSValue(caTransform3D: squashed($0)) }
            squasher.add(track("transform", shapes), forKey: "visit")
            let gaze = track("transform.translation.x", path.gaze.map { $0 * size })
            gaze.isAdditive = true
            face.add(gaze, forKey: "visit")
            lookAhead()
        }
        let interval = path.greeting
        let length = interval.upperBound - interval.lowerBound
        if length > 0 { flashFace(greeting, duration: length, beginTime: start + interval.lowerBound) }
        if !reduceMotion { pauseBlinking(for: visitEnds - now, from: nil) }
    }

    // MARK: Blinking

    /// Blinks wait while the layer is out of sight, and `visible` resumes them.
    func setIdles(_ idles: Bool, visible: Bool) {
        let wanted = idles && visible
        guard wanted != self.idles else { return }
        self.idles = wanted
        if !wanted {
            stopBlinking()
            if dozed, !idles { setMood(.idle, animated: false) }
        } else { syncBlinking() }
    }

    /// Wakes it from a long rest. A face shown sleepy on purpose stays.
    func wake(animated: Bool) {
        blinks = 0
        if dozed { setMood(.idle, animated: animated) }
    }

    private func syncBlinking() {
        guard idles, mood.expression.blinks, size > 0 else { stopBlinking(); return }
        guard leftEye.animation(forKey: "blink") == nil else { return }
        scheduleBlink()
    }

    private func stopBlinking() {
        blinkRelay?.target = nil
        blinkRelay = nil
        leftEye.removeAnimation(forKey: "blink")
        rightEye.removeAnimation(forKey: "blink")
        // A glance on its way goes with the blink it led to; one under way
        // finishes, so the eyes never jump.
        if let glance = attention.animation(forKey: "idleGlance"), glance.beginTime > CACurrentMediaTime() {
            attention.removeAnimation(forKey: "idleGlance")
        }
    }

    private func pauseBlinking(for duration: TimeInterval, from begin: CFTimeInterval?) {
        let end = (begin ?? CACurrentMediaTime()) + max(0, duration)
        blinksResume = max(blinksResume, end)
        guard idles else { return }
        stopBlinking()
        syncBlinking()
    }

    /// One blink, a few seconds from now. It starts the next one when it ends,
    /// so blinking costs a short animation every few seconds and nothing in between.
    private func scheduleBlink() {
        let now = CACurrentMediaTime()
        let interval = NotchMascotSupport.blinkInterval(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let delay = max(0, blinksResume - now) + Double.random(in: interval)
        let twice = Double.random(in: 0...1) < 0.18
        let samples: [Sample] = twice
            ? [(0, 1), (0.2, 0.1), (0.4, 1), (0.58, 1), (0.78, 0.1), (1, 1)]
            : [(0, 1), (0.45, 0.1), (1, 1)]
        let blink = curve("transform.scale.y", twice ? 0.44 : 0.17, samples, start: now + delay)
        // Reduce Motion: the eyes close and open without a motion between.
        if reduceMotion { blink.calculationMode = .discrete }
        // Now and then its eyes wander to one side, and the blink comes as
        // they find their way back, as eyes do. Not while they follow
        // something, which would pull them apart.
        if !twice, !reduceMotion, now - attended > 3, Double.random(in: 0...1) < NotchMascotSupport.glanceChance {
            let away = CATransform3DMakeTranslation((Bool.random() ? 1 : -1) * size * 0.12, 0, 0)
            let glance = CAKeyframeAnimation(keyPath: "transform")
            glance.values = [CATransform3DIdentity, away, away, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
            glance.keyTimes = [0, 0.2, 0.8, 1]
            glance.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1),
                                      CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut)]
            glance.duration = 1.3
            // On top of wherever the eyes look, so nothing else is undone.
            glance.isAdditive = true
            glance.beginTime = blink.beginTime - 1.1
            attention.add(glance, forKey: "idleGlance")
        }
        let relay = NotchMascotAnimationRelay(target: self)
        blinkRelay = relay
        blink.delegate = relay
        leftEye.add(blink, forKey: "blink")
        let pair = blink.copy() as? CAKeyframeAnimation ?? blink
        pair.delegate = nil
        rightEye.add(pair, forKey: "blink")
    }

    fileprivate func blinkDidStop(finished: Bool, relay: NotchMascotAnimationRelay) {
        guard finished, relay === blinkRelay, idles else { return }
        blinkRelay = nil
        blinks += 1
        // A long rest makes its eyes heavy, and it stops blinking then.
        if mood == .idle, blinks >= NotchMascotSupport.blinksBeforeSleep(hour: Calendar.current.component(.hour, from: Date())) {
            setMood(.sleepy, animated: true)
            dozed = true
            return
        }
        syncBlinking()
    }
}

/// Core Animation keeps its delegate alive. This one keeps only a weak
/// reference, so a companion taken off screen is let go even with a blink pending.
private final class NotchMascotAnimationRelay: NSObject, CAAnimationDelegate {
    weak var target: NotchMascotRig?

    init(target: NotchMascotRig) { self.target = target }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        target?.blinkDidStop(finished: flag, relay: self)
    }
}

/// Holds the companion in a view. It draws only through its layers and never
/// takes a click: what it stands on decides what a click does.
final class NotchMascotHostView: NSView {
    let mascot = NotchMascotRig()
    private let stage = CALayer()
    private let visibilityMask = CAShapeLayer()
    private var visibilityObserver: NSObjectProtocol?
    private var idlesWhenVisible = false
    private var playedVisit: UUID?
    private var lastCueID = 0
    /// The face last asked for. Asked again, it changes nothing: a companion
    /// grown sleepy on its own stays so until something new happens.
    private var requestedMood: NotchMascotMood?
    /// Where it stands, its center, or nil for the middle of the view, and
    /// where it can be seen, nil everywhere. Kept for when the view is resized.
    private var placement: (center: CGPoint?, visible: [CGRect]?) = (nil, nil)
    /// A resting companion's eyes follow the pointer over the island, and
    /// the pointer wakes it from a long rest.
    var followsPointer = false {
        didSet {
            guard followsPointer != oldValue else { return }
            updateTrackingAreas()
            if !followsPointer { mascot.lookAhead() }
        }
    }
    private var pointerArea: NSTrackingArea?
    private var playedReaction: UUID?
    /// A fresh reaction for a strip not yet in its window.
    private var waitingReaction: (event: NotchMascotReactionEvent, lift: CGFloat)?
    /// The pointer resting on it for a moment is a pat on the head.
    private var pettingWork: DispatchWorkItem?
    private var lastPetting: CFTimeInterval = 0
    /// A cameo's reaction, waiting for it to land.
    private var cameoWork: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.isGeometryFlipped = true
        root.masksToBounds = false
        layer = root
        wantsLayer = true
        stage.actions = ["position": NSNull(), "bounds": NSNull(), "mask": NSNull()]
        root.addSublayer(stage)
        stage.addSublayer(mascot.root)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        if let dragObserver { NotificationCenter.default.removeObserver(dragObserver) }
        if let yieldObserver { NotificationCenter.default.removeObserver(yieldObserver) }
        cameoWork?.cancel()
    }

    /// In the island's drop hint, its eyes follow a file dragged anywhere on screen.
    var followsDrag = false {
        didSet {
            guard followsDrag != oldValue else { return }
            if let dragObserver { NotificationCenter.default.removeObserver(dragObserver) }
            dragObserver = followsDrag
                ? NotificationCenter.default.addObserver(forName: .notchMascotDragMoved, object: nil, queue: .main) {
                    [weak self] _ in self?.followDrag()
                }
                : nil
        }
    }
    private var dragObserver: NSObjectProtocol?

    private func followDrag() {
        guard let window else { return }
        let point = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        mascot.attend(to: NotchMascotSupport.pointerGaze(from: mascot.root.position, to: point, size: mascot.size))
    }

    /// Resting in the closed island, it fades out in the first half of the
    /// crossfade an arriving activity brings, and the strip comes in over the
    /// second. SwiftUI fades a hosted view out over the whole crossfade
    /// whatever its transition says, which left it half seen over the text.
    var yieldsToActivities = false {
        didSet {
            guard yieldsToActivities != oldValue else { return }
            if let yieldObserver { NotificationCenter.default.removeObserver(yieldObserver) }
            yieldObserver = yieldsToActivities
                ? NotificationCenter.default.addObserver(forName: .notchMascotRestYields, object: nil, queue: .main) {
                    [weak self] _ in self?.yieldToActivity()
                }
                : nil
        }
    }
    private var yieldObserver: NSObjectProtocol?

    private func yieldToActivity() {
        guard window != nil, let root = layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = NotchMascotMotion.restCrossfade / 2
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        root.add(fade, forKey: "yield")
        // The view is gone once the crossfade is over. One still on screen
        // after it comes back.
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchMascotMotion.restCrossfade * 2) { [weak self] in
            self?.layer?.removeAnimation(forKey: "yield")
        }
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        visibilityObserver = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                   object: window, queue: .main) { [weak self] _ in
                self?.syncIdling()
            }
        }
        syncIdling()
        if window != nil, let waiting = waitingReaction {
            waitingReaction = nil
            playReaction(waiting.event, lift: waiting.lift)
        }
    }

    override func viewDidHide() { super.viewDidHide(); syncIdling() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncIdling() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        pointerArea = nil
        guard followsPointer else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard followsPointer else { return }
        greetPointer()
        follow(event)
    }

    /// The pointer coming back wakes it, with a stretch from a doze.
    private func greetPointer() {
        if mascot.isDozing, !mascot.isVisiting { mascot.react(.wakeUp, lift: 0) } else { mascot.wake(animated: true) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard followsPointer else { return }
        follow(event)
        notePetting(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard followsPointer else { return }
        pettingWork?.cancel(); pettingWork = nil
        mascot.lookAhead(after: 0.25)
    }

    /// A second of the pointer resting on it brings out the hearts, at most
    /// once in a while. One work item waits per pat, nothing ticks.
    private func notePetting(at point: CGPoint) {
        let center = mascot.root.position
        let reach = mascot.size / 2 + 3
        let inside = abs(point.x - center.x) <= reach && abs(point.y - center.y) <= reach
        guard inside && !mascot.isVisiting else {
            pettingWork?.cancel()
            pettingWork = nil
            return
        }

        // Moving within the box must not restart a pending dwell.
        guard pettingWork == nil,
              CACurrentMediaTime() - lastPetting > NotchMascotReactionGate.repeatInterval else { return }
        let dwell = DispatchWorkItem { [weak self] in self?.finishPetting() }
        pettingWork = dwell
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: dwell)
    }

    private func finishPetting() {
        pettingWork = nil
        lastPetting = CACurrentMediaTime()
        mascot.react(.love, lift: 0)
        guard NotchSupport.usesHapticFeedback() else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    /// Plays a reaction the island published, once, and only while it is
    /// fresh: a strip drawn after its moment, as the island closes, keeps still.
    func react(_ event: NotchMascotReactionEvent?, lift: CGFloat) {
        guard let event, event.id != playedReaction else { return }
        playedReaction = event.id
        guard window != nil else { waitingReaction = (event, lift); return }
        playReaction(event, lift: lift)
    }

    private func playReaction(_ event: NotchMascotReactionEvent, lift: CGFloat) {
        guard CACurrentMediaTime() - event.start < 1.5, !mascot.isVisiting else { return }
        mascot.react(event.reaction, lift: lift)
    }

    /// Moves come only while the pointer moves over it: nothing runs while
    /// it rests, and each look is one short animation from where the eyes are.
    private func follow(_ event: NSEvent) {
        guard !mascot.isVisiting else { return }
        let point = convert(event.locationInWindow, from: nil)
        mascot.attend(to: NotchMascotSupport.pointerGaze(from: mascot.root.position, to: point, size: mascot.size))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        mascot.configure(look: mascot.look, size: mascot.size, contentsScale: backingScale)
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private var isOnScreen: Bool {
        !isHiddenOrHasHiddenAncestor && window?.isVisible == true
            && window?.occlusionState.contains(.visible) == true
    }

    private func syncIdling() {
        mascot.setIdles(idlesWhenVisible, visible: isOnScreen)
    }

    func configure(look: NotchMascotLook, size: CGFloat, mood: NotchMascotMood, idles: Bool,
                   reduceMotion: Bool, animated: Bool) {
        mascot.reduceMotion = reduceMotion
        let shift = figureShift
        mascot.configure(look: look, size: size, contentsScale: backingScale)
        if figureShift != shift { applyPlacement() }
        if mood != requestedMood {
            requestedMood = mood
            mascot.setMood(mood, animated: animated && window != nil)
        }
        idlesWhenVisible = idles
        syncIdling()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyPlacement()
    }

    /// Grows or shrinks it about the middle of this view, as from one size
    /// of it to another.
    func scale(from start: CGFloat, to end: CGFloat, duration: CFTimeInterval,
               timing: CAMediaTimingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.removeAnimation(forKey: "scale")
        stage.transform = CATransform3DMakeScale(end, end, 1)
        if duration > 0, start != end, !mascot.reduceMotion {
            let grow = CABasicAnimation(keyPath: "transform")
            grow.fromValue = NSValue(caTransform3D: CATransform3DMakeScale(start, start, 1))
            grow.toValue = NSValue(caTransform3D: CATransform3DMakeScale(end, end, 1))
            grow.duration = duration
            grow.timingFunction = timing
            stage.add(grow, forKey: "scale")
        }
        CATransaction.commit()
    }

    /// Where it stands, its center in this view or nil for the middle, and
    /// where it can be seen: nil everywhere, or only inside `visible`.
    func place(at center: CGPoint?, visible: [CGRect]?) {
        placement = (center, visible)
        applyPlacement()
    }

    /// Its box's offset from the figure's own middle, so that what a caller
    /// centres, at rest or on a visit, is the body that shows.
    private var figureShift: CGFloat { NotchMascotGeometry.figureOffset(mascot.look) * mascot.size }

    private func applyPlacement() {
        let midpoint = CGPoint(x: bounds.midX, y: bounds.midY)
        var position = placement.center ?? midpoint
        position.y -= figureShift

        CATransaction.begin()
        defer { CATransaction.commit() }
        CATransaction.setDisableActions(true)
        // A scaled stage has no reliable frame.
        stage.bounds = CGRect(origin: .zero, size: bounds.size)
        stage.position = midpoint
        if mascot.root.position != position { mascot.root.position = position }
        setVisibleRegions(placement.visible)
    }

    private func setVisibleRegions(_ regions: [CGRect]?) {
        // nil removes clipping. An empty path hides the entire figure.
        guard let regions else {
            if stage.mask != nil { stage.mask = nil }
            return
        }
        let path = CGMutablePath()
        path.addRects(regions)
        visibilityMask.path = path
        if stage.mask !== visibilityMask { stage.mask = visibilityMask }
    }

    func play(_ cue: NotchMascotCue, id: Int) {
        guard id != lastCueID else { return }
        lastCueID = id
        guard window != nil else { return }
        mascot.play(cue)
    }

    /// Plays `visit` once. A cameo's reaction plays as it lands, `lift`
    /// being how high a hop may take it there.
    func playVisit(_ visit: NotchMascotVisit?, path: @autoclosure () -> NotchMascotPath, baseline: CGFloat,
                   stand: CGPoint, lift: CGFloat) {
        let offset = figureShift
        let landing = CGPoint(x: stand.x, y: stand.y - offset)
        guard let visit else {
            if !mascot.isVisiting { mascot.clearFinishedVisit() }
            else if mascot.stands(at: landing) { mascot.endVisit() }
            return
        }
        guard playedVisit != visit.id else { return }
        playedVisit = visit.id
        cameoWork?.cancel()
        cameoWork = nil
        mascot.wake(animated: false)
        mascot.playVisit(path(), greeting: visit.greeting, baseline: baseline - offset, stand: landing,
                         start: visit.start, holdsEnd: visit.kind.endsOutOfSight)
        scheduleCameo(visit, lift: lift)
    }

    private func scheduleCameo(_ visit: NotchMascotVisit, lift: CGFloat) {
        guard let reaction = visit.kind.reaction else { return }
        let alreadyHere = visit.kind == .linger(reaction)
        let due = visit.start + (alreadyHere ? 0 : NotchMascotMotion.cameoArrival)
        let wait = due - CACurrentMediaTime()
        guard wait > -0.2 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.cameoWork = nil
            self?.mascot.react(reaction, lift: lift)
        }
        cameoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, wait), execute: work)
    }
}

/// The companion on its own, centred in its frame: the Command Bar's face
/// and the Settings preview.
struct NotchMascotView: NSViewRepresentable {
    var look: NotchMascotLook
    var mood: NotchMascotMood = .idle
    var size: CGFloat
    var idles = true
    /// A one-off motion, played whenever `cueID` changes.
    var cue: NotchMascotCue? = nil
    var cueID = 0
    /// Its eyes follow a file being dragged toward the island.
    var followsDrag = false
    /// A reaction it plays once, as it first shows: a notice's.
    var reaction: NotchMascotReaction? = nil

    func makeNSView(context: Context) -> NotchMascotHostView {
        let view = NotchMascotHostView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        view.followsDrag = followsDrag
        view.configure(look: look, size: size, mood: mood, idles: idles,
                       reduceMotion: context.environment.accessibilityReduceMotion, animated: false)
        if let reaction {
            // Small in a notice, it hops a little higher for its size to read.
            view.react(NotchMascotReactionEvent(id: UUID(), reaction: reaction, start: CACurrentMediaTime()),
                       lift: size * 0.32)
        }
        return view
    }

    func updateNSView(_ view: NotchMascotHostView, context: Context) {
        view.configure(look: look, size: size, mood: mood, idles: idles,
                       reduceMotion: context.environment.accessibilityReduceMotion, animated: true)
        view.place(at: nil, visible: nil)
        if let cue { view.play(cue, id: cueID) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NotchMascotHostView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? size, height: proposal.height ?? size)
    }
}

/// The companion in a closed strip: resting beside the camera, or strolling
/// through on a visit. It is hidden behind the camera as it passes.
struct NotchMascotTrackView: NSViewRepresentable {
    var look: NotchMascotLook
    var track: NotchMascotTrack
    /// Whether it stands at its resting place, or only comes for the visit.
    var rests: Bool
    var visit: NotchMascotVisit?
    /// The face it keeps at rest: wide awake while Keep Awake holds the Mac up.
    var mood: NotchMascotMood = .idle
    var reaction: NotchMascotReactionEvent?
    /// Switched off, the Settings preview shows it asleep: eyes shut, no
    /// blinking, and no eyes for the pointer.
    var awake = true
    /// It rests in the closed island and fades out early as an activity takes its place.
    var yieldsToActivities = false

    func makeNSView(context: Context) -> NotchMascotHostView {
        NotchMascotHostView(frame: CGRect(x: 0, y: 0, width: track.width, height: track.height))
    }

    func updateNSView(_ view: NotchMascotHostView, context: Context) {
        view.configure(look: look, size: track.size, mood: awake ? mood : .sleepy, idles: rests && awake,
                       reduceMotion: context.environment.accessibilityReduceMotion, animated: true)
        // Off stage at the far end once a visit is over, so nothing jumps
        // when its last frame hands back to where it stands.
        let x = rests ? track.rest : track.mirrored ? -track.size * 2 : track.width + track.size * 2
        var visible: [CGRect]?
        if let hidden = track.hidden {
            visible = [CGRect(x: -track.size * 3, y: -track.height, width: hidden.lowerBound + track.size * 3,
                              height: track.height * 3),
                       CGRect(x: hidden.upperBound, y: -track.height, width: track.width - hidden.upperBound + track.size * 3,
                              height: track.height * 3)]
        }
        view.place(at: CGPoint(x: x, y: track.baseline), visible: visible)
        view.followsPointer = rests && awake
        view.yieldsToActivities = yieldsToActivities
        // A countdown is watched from the camera's left whatever the side.
        let stand = visit?.kind.watchesTimer == true ? track.leftSide.rest : track.rest
        view.playVisit(visit, path: NotchMascotMotion.path(for: visit?.kind ?? .pass, on: track),
                       baseline: track.baseline, stand: CGPoint(x: stand, y: track.baseline),
                       lift: track.hop(0.22))
        if rests { view.react(reaction, lift: track.hop(0.22)) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NotchMascotHostView, context: Context) -> CGSize? {
        CGSize(width: track.width, height: track.height)
    }
}

/// The companion over an activity's closed strip, which steps aside while
/// it visits or comes out to react. `track` is nil when the strip has no
/// room for it.
struct NotchMascotActivityVisit: ViewModifier {
    @ObservedObject var service: NotchService
    let track: NotchMascotTrack?
    /// The island's own strip, the only one that names its song.
    var ownStrip = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // A lap or a homecoming ends where it rests, which an activity's
        // strip has no place for, so only what ends out of sight comes over it.
        // A countdown is watched from beside a camera; a capsule copy has
        // none, and stepping its timer aside there would only blank it.
        let visit = track == nil ? nil : service.mascotVisit.flatMap {
            $0.kind.endsOutOfSight && !($0.kind.watchesTimer && track?.hidden == nil) ? $0 : nil
        }
        // Reacting or watching a countdown beside a camera, it covers only
        // the wing it stands in, as the black of the closed island, and the
        // other side stays in view. A capsule has no wings, so what it shows
        // steps aside instead.
        let hidden = track?.hidden
        let ownWing = visit?.kind.takesOnlyItsWing == true && hidden != nil
        let stepsAside = visit != nil && service.mascotStepsAside && !ownWing
        // A countdown is watched from the camera's left whatever the side.
        let rightWing = track?.mirrored == true && visit?.kind.watchesTimer == false
        // Beside a strip naming its song, the black starts where the words
        // end, which the cover's inset leaves less room before than spacing.
        let clearance = ownStrip && !rightWing && service.namedMusicWings != nil
            ? max(0, NotchMusicStripLayout.coverInset(service.compactActivityGeometry) - NotchMusicStripLayout.spacing) : 0
        content
            .opacity(stepsAside ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: stepsAside)
            .overlay(alignment: .top) {
                // Handed back with the strip, halfway home, so what it covered
                // returns as it goes behind the camera. Laid out on the
                // companion's own track, which stays on the camera however far
                // a strip reaches to one side.
                if ownWing, service.mascotStepsAside, let track, let hidden {
                    Color.black
                        .frame(width: rightWing ? track.width - hidden.upperBound : max(0, hidden.lowerBound - clearance),
                               height: track.height)
                        .offset(x: rightWing ? hidden.upperBound : clearance)
                        .frame(width: track.width, alignment: .leading)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: ownWing && service.mascotStepsAside)
            .overlay(alignment: .top) {
                if let track, let visit {
                    NotchMascotTrackView(look: NotchMascotSupport.look(), track: track, rests: false, visit: visit,
                                         mood: service.mascotRestingMood)
                        .frame(width: track.width, height: track.height)
                        .allowsHitTesting(false)
                }
            }
    }
}
