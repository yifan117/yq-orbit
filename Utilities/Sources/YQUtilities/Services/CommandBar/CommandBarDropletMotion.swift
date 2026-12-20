// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import CoreGraphics
import Foundation

/// One moment of the drop that carries the Command Bar out of the Dynamic
/// Island, in points from the top left of the area it falls through.
struct CommandBarDropletFrame: Equatable {
    /// The drop itself, which ends as the bar's field.
    var bead: CGRect
    var radius: CGFloat
    /// The neck still joining it to the island, from the island's edge down
    /// to `neckEnd`: `neckRoot` wide at the edge, `neckTip` at its end.
    var neckEnd: CGFloat
    var neckRoot: CGFloat
    var neckTip: CGFloat
    /// The companion riding inside, and its size as a share of the bar's.
    var mascot: CGPoint
    var mascotScale: CGFloat
}

/// The drop's whole motion, sampled densely enough for Core Animation to
/// play the frames as given: liquid stretching from the island's lower edge,
/// a bead pinching off and falling, a little squash as it lands, and the
/// spring that opens it into the bar. And the same in reverse.
struct CommandBarDropletMotion: Equatable {
    var frames: [CommandBarDropletFrame] = []
    var keyTimes: [Double] = []
    var duration: TimeInterval = 0
    /// When the companion's face settles from surprise, in seconds.
    var landing: TimeInterval = 0
    /// When the shape has all but arrived and the bar itself can take over,
    /// while the drop fades through its last half point of swing.
    var reveal: TimeInterval = 0

    /// The bar hangs this far below the island, where the drop lands.
    static let landingGap: CGFloat = 16
    static let beadSide: CGFloat = 26
    /// The companion's size in the bar's field.
    static let mascotSize: CGFloat = 22
    /// Its size riding in the drop, as a share of that.
    static let ridingScale: CGFloat = 0.7
    /// The neck roots this far inside the island, so it grows out of its edge.
    static let rootDepth: CGFloat = 6
    /// The field's corners, as the bar draws them.
    static let fieldRadius: CGFloat = 22
    /// Typed into as it falls, the bar fades in at once over this long, and
    /// what is left of the fall plays under it within the same time.
    static let hurriedReveal: TimeInterval = 0.12
    /// Closed as it falls, the drop rises back the way it came within this long.
    static let rewindLength: TimeInterval = 0.2
    private static let rate: Double = 120

    /// The frame on screen `elapsed` seconds into the motion.
    func frameIndex(at elapsed: TimeInterval) -> Int {
        guard duration > 0 else { return 0 }
        let target = elapsed / duration
        var low = 0
        var high = keyTimes.count
        while low < high {
            let mid = low + (high - low) / 2
            if keyTimes[mid] <= target { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    func remainder(from index: Int, within limit: TimeInterval) -> CommandBarDropletMotion {
        segment(start: index, step: 1, limit: limit)
    }

    func rewound(from index: Int, within limit: TimeInterval) -> CommandBarDropletMotion {
        segment(start: index, step: -1, limit: limit)
    }

    private func segment(start: Int, step: Int, limit: TimeInterval) -> Self {
        guard !frames.isEmpty, frames.count == keyTimes.count else { return Self() }
        let first = min(max(start, 0), frames.count - 1)
        let last = step > 0 ? frames.count - 1 : 0
        let origin = keyTimes[first]
        let span = step > 0 ? 1 - origin : origin
        var clip = Self()
        clip.duration = first == last ? 0 : min(limit, duration * span)
        for i in stride(from: first, through: last, by: step) {
            clip.frames.append(frames[i])
            let distance = Double(step) * (keyTimes[i] - origin)
            clip.keyTimes.append(span > 0 && distance != 0 ? distance / span : 0)
        }
        return clip
    }

    // Both directions sample the same inclusive clock. Keep time in seconds
    // for the springs and normalise only the key times consumed by CA.
    private static func sample(_ duration: TimeInterval,
                               render: (TimeInterval) -> CommandBarDropletFrame) -> Self {
        let intervals = max(2, Int(ceil(duration * rate)))
        var motion = Self()
        motion.duration = duration
        motion.frames.reserveCapacity(intervals + 1)
        motion.keyTimes.reserveCapacity(intervals + 1)
        for i in 0...intervals {
            motion.keyTimes.append(Double(i) / Double(intervals))
            motion.frames.append(render(duration * Double(i) / Double(intervals)))
        }
        return motion
    }

    private struct Neck {
        var end: CGFloat
        var root: CGFloat = 0
        var tip: CGFloat = 0

        func frame(edge: CGFloat, bead: CGRect, radius: CGFloat,
                   icon: CGPoint, scale: CGFloat) -> CommandBarDropletFrame {
            CommandBarDropletFrame(bead: bead, radius: radius, neckEnd: max(edge - 1, end),
                                   neckRoot: max(0, root), neckTip: max(0, tip),
                                   mascot: icon, mascotScale: scale)
        }
    }

    private static func mix(_ x: CGFloat, _ y: CGFloat, _ t: CGFloat) -> CGFloat {
        x + (y - x) * t
    }

    private static func blend(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: mix(a.x, b.x, t), y: mix(a.y, b.y, t))
    }

    private static func bounds(_ center: CGPoint, _ size: CGSize) -> CGRect {
        CGRect(origin: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), size: size)
    }

    /// From the island's lower edge at `edge`, centred on `centerX`, into
    /// the bar's `field`, with the companion's place at `icon`.
    static func drop(edge: CGFloat, centerX: CGFloat, field: CGRect, icon: CGPoint) -> CommandBarDropletMotion {
        let side = beadSide
        let land = CGPoint(x: centerX, y: field.midY)
        let stretchEnd: TimeInterval = 0.12
        let pinchEnd: TimeInterval = 0.20
        let pinched = edge + side * 0.95
        let fall = TimeInterval(min(0.14, max(0.06, Double(max(0, land.y - pinched)) / 380)))
        let fallEnd = pinchEnd + fall
        let neckBack: TimeInterval = 0.12
        let openStart = fallEnd + 0.04
        let squashed = CGSize(width: side * 1.3, height: side * 0.72)
        let widthSpring = NotchMotion.Spring(duration: 0.3, bounce: 0.18)
            .limited(travel: max(1, field.width - squashed.width), limit: 6)
        let heightSpring = NotchMotion.Spring(duration: 0.24, bounce: 0.2)
            .limited(travel: abs(field.height - squashed.height), limit: 3)
        let openLength = settling(widthSpring, from: squashed.width, to: field.width)
        let duration = openStart + max(openLength, settling(heightSpring, from: squashed.height, to: field.height))
        let revealWidth = settling(widthSpring, from: squashed.width, to: field.width, within: 2)
        let revealHeight = settling(heightSpring, from: squashed.height, to: field.height, within: 1)
        var releaseY = edge

        // Prior to detachment both the neck and mascot follow the bead.
        // Remember the last sampled attachment point for the recoil.
        func attached(at t: Double) -> CommandBarDropletFrame {
            let size: CGSize
            let neck: Neck
            let y: CGFloat
            if t < stretchEnd {
                let u = ease(t / stretchEnd)
                y = edge - side * 0.25 + side * 0.7 * u
                size = CGSize(width: side * (0.8 + 0.12 * u), height: side * (0.7 + 0.42 * u))
                neck = Neck(end: y, root: 22 - 6 * u, tip: size.width * (0.5 - 0.08 * u))
            } else {
                let u = (t - stretchEnd) / (pinchEnd - stretchEnd)
                y = edge + side * 0.45 + side * 0.5 * (u * u)
                size = CGSize(width: side * (0.92 + 0.08 * u), height: side * (1.12 - 0.06 * u))
                neck = Neck(end: y - size.height * 0.3 * u, root: 16 - 6 * u,
                            tip: size.width * 0.42 * (1 - u))
            }
            releaseY = neck.end
            let point = CGPoint(x: centerX, y: y)
            return neck.frame(edge: edge, bead: bounds(point, size), radius: min(size.width, size.height) / 2,
                              icon: point, scale: ridingScale)
        }

        var motion = sample(duration) { t in
            if t < pinchEnd { return attached(at: t) }
            let recoil = min(1, (t - pinchEnd) / neckBack)
            let root = 10 * (1 - recoil)
            let neck = Neck(end: mix(releaseY, edge - 1, ease(recoil)), root: root,
                            tip: min(3, root * 0.3) * min(1, recoil / 0.25))
            let size: CGSize
            var point = land
            var spread: CGFloat = 0
            var opening: CGFloat = 0
            switch t {
            case ..<fallEnd:
                let u = (t - pinchEnd) / fall
                point.y = mix(pinched, land.y, u * u)
                size = CGSize(width: side * 0.96, height: side * 1.06)
            case ..<openStart:
                let u = ease((t - fallEnd) / (openStart - fallEnd))
                size = CGSize(width: mix(side, squashed.width, u), height: mix(side, squashed.height, u))
            default:
                let x = widthSpring.progress(at: t - openStart)
                let y = heightSpring.progress(at: t - openStart)
                size = CGSize(width: max(side / 2, mix(squashed.width, field.width, x)),
                              height: max(side / 2, mix(squashed.height, field.height, y)))
                opening = min(1, y)
                let travel = max(1, field.width - squashed.width)
                spread = min(1, max(0, (size.width - squashed.width) / travel))
                point.x = mix(centerX, field.midX, spread)
            }
            let round = min(size.width, size.height) / 2
            let radius = round * (1 - opening) + min(fieldRadius, round) * opening
            return neck.frame(edge: edge, bead: bounds(point, size), radius: radius,
                              icon: blend(point, icon, spread), scale: mix(ridingScale, 1, min(1, spread * 1.4)))
        }
        motion.landing = fallEnd
        motion.reveal = min(duration, openStart + max(revealWidth, revealHeight))
        let end = motion.frames.count - 1
        motion.frames[end].bead = field
        motion.frames[end].radius = min(fieldRadius, field.height / 2)
        motion.frames[end].mascot = icon
        motion.frames[end].mascotScale = 1
        return motion
    }

    /// The way back: the bar folds to its field and into a drop, which rises
    /// back into the island.
    static func retract(edge: CGFloat, centerX: CGFloat, bar: CGRect, field: CGRect,
                        icon: CGPoint) -> CommandBarDropletMotion {
        let side = beadSide
        let fold: TimeInterval = bar.height > field.height + 1 ? 0.1 : 0
        let shrinkSpring = NotchMotion.Spring(duration: 0.26, bounce: 0)
        let shrink = settling(shrinkSpring, from: field.width, to: side)
        let rise: TimeInterval = 0.16
        let absorb: TimeInterval = 0.06
        let riseStart = fold + shrink * 0.55
        let duration = riseStart + rise + absorb
        let rest = CGPoint(x: centerX, y: field.midY)
        let corner = min(fieldRadius, field.height / 2)

        func bridge(at point: CGPoint, size: CGSize) -> Neck {
            let gap = point.y - size.height / 2 - edge
            let near = ease(1 - gap / (side * 1.6))
            let reach = side * 0.3 * near
            let contact = min(1, max(0, (reach + 2 - gap) / 4))
            let bulb = 9 * near
            let extensionY = point.y - size.height * 0.2 - edge - reach
            return Neck(end: edge + reach + extensionY * contact, root: mix(bulb, 14, contact),
                        tip: mix(bulb * 0.45, size.width * 0.45, contact))
        }

        var motion = sample(duration) { t in
            var neck = Neck(end: edge)
            if t < fold {
                var panel = bar
                panel.size.height = mix(bar.height, field.height, ease(t / fold))
                return neck.frame(edge: edge, bead: panel, radius: corner, icon: icon, scale: 1)
            }
            let shrinkage = shrinkSpring.progress(at: t - fold)
            var size = CGSize(width: mix(field.width, side, shrinkage), height: mix(field.height, side, shrinkage))
            var point = CGPoint(x: mix(field.midX, centerX, shrinkage), y: rest.y)
            if t >= riseStart {
                let ascent = min(1, (t - riseStart) / rise)
                let target = edge + side * 0.2
                size.width *= 1 - 0.15 * ascent
                size.height *= 1 + 0.2 * ascent
                if t < riseStart + rise {
                    point.y = mix(rest.y, target, ascent * ascent)
                    neck = bridge(at: point, size: size)
                } else {
                    let absorbed = min(1, (t - riseStart - rise) / absorb)
                    point.y = target - side * 0.8 * absorbed
                    size.width *= 1 - 0.4 * absorbed
                    size.height *= 1 - 0.4 * absorbed
                    neck = Neck(end: point.y - size.height * 0.2, root: 14 * (1 - absorbed),
                                tip: size.width * 0.45 * (1 - absorbed))
                }
            }
            let radius = min(size.width, size.height) / 2 * shrinkage + corner * (1 - shrinkage)
            return neck.frame(edge: edge, bead: bounds(point, size), radius: radius,
                              icon: blend(icon, point, shrinkage), scale: mix(1, ridingScale, shrinkage))
        }
        motion.frames[motion.frames.count - 1].mascotScale = ridingScale
        return motion
    }

    /// The neck's outline, with the same curves at every moment so one frame
    /// can turn into the next: from the island's edge, inside it by
    /// `rootDepth`, down to its end, round there, and back up.
    static func neckPath(_ frame: CommandBarDropletFrame, edge: CGFloat, centerX: CGFloat) -> CGPath {
        let top = edge - rootDepth
        let bottom = max(top, frame.neckEnd)
        let length = bottom - top
        let root = frame.neckRoot, tip = frame.neckTip
        let path = CGMutablePath()
        path.move(to: CGPoint(x: centerX - root - rootDepth, y: top))
        // Flaring from the edge, narrowing toward the drop.
        path.addCurve(to: CGPoint(x: centerX - tip, y: bottom),
                      control1: CGPoint(x: centerX - root * 0.55 - tip * 0.45, y: top + rootDepth + length * 0.12),
                      control2: CGPoint(x: centerX - tip, y: bottom - length * 0.45))
        path.addCurve(to: CGPoint(x: centerX + tip, y: bottom),
                      control1: CGPoint(x: centerX - tip, y: bottom + tip * 0.6),
                      control2: CGPoint(x: centerX + tip, y: bottom + tip * 0.6))
        path.addCurve(to: CGPoint(x: centerX + root + rootDepth, y: top),
                      control1: CGPoint(x: centerX + tip, y: bottom - length * 0.45),
                      control2: CGPoint(x: centerX + root * 0.55 + tip * 0.45, y: top + rootDepth + length * 0.12))
        path.closeSubpath()
        return path
    }

    private static func ease(_ share: Double) -> CGFloat {
        let clamped = min(1, max(0, share))
        return CGFloat(clamped * clamped * (3 - 2 * clamped))
    }

    /// When a spring from `from` to `to` stays within `within` points of it.
    private static func settling(_ spring: NotchMotion.Spring, from: CGFloat, to: CGFloat,
                                 within: Double = 0.5) -> TimeInterval {
        let travel = abs(to - from)
        guard Double(travel) > within else { return 0 }
        let step = 1.0 / 240
        var settled = step
        var time = step
        while time < 2 {
            if abs(1 - spring.progress(at: time)) * Double(travel) > within { settled = time + step }
            time += step
        }
        return settled
    }
}
