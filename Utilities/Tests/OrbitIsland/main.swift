// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
import SwiftUI
import QuartzCore

enum UtilityStyle { static let peach = Color.orange }
enum NotchMascotSupport {
    static let glanceChance = 0.0
    static func blinkInterval(lowPower: Bool) -> ClosedRange<Double> { 3...3 }
    static func blinksBeforeSleep(hour: Int) -> Int { 4 }
}

func snapshot(_ layer: CALayer, path: String = "root") {
    for key in (layer.animationKeys() ?? []).sorted() {
        let animation = layer.animation(forKey: key)!
        let track = animation as? CAKeyframeAnimation
        let values = (track?.values ?? []).map { value -> String in
            if track?.keyPath == "path" { return "eye" }
            if track?.keyPath == "fillColor" { return "colour" }
            if let number = value as? NSNumber { return String(number.doubleValue) }
            if track?.keyPath == "transform", let boxed = value as? NSValue {
                let t = boxed.caTransform3DValue
                return String(describing: [t.m11, t.m22, t.m41, t.m42])
            }
            return String(describing: value)
        }
        print(path, key, animation.duration, track?.keyTimes ?? [], values,
              animation.isRemovedOnCompletion, track?.isAdditive ?? false,
              track?.calculationMode.rawValue ?? "-")
    }
    for (index, child) in (layer.sublayers ?? []).enumerated() {
        snapshot(child, path: path + ".\(index)")
    }
}

let route = NotchMascotPath(keyTimes: [0, 0.5, 1], x: [1, 3, 5], lift: [0, 2, 0],
                            squash: [0, -0.1, 0], gaze: [0, 0.1, 0], duration: 4, greeting: 1...2)
for reduced in [false, true] {
    for reaction in NotchMascotReaction.allCases {
        let rig = NotchMascotRig()
        rig.reduceMotion = reduced
        rig.configure(look: .init(style: .robot, shape: .egg, palette: .mint), size: 20, contentsScale: 2)
        rig.react(reaction, lift: 10)
        precondition(rig.mood == .idle)
        let jump = rig.root.sublayers?.first?.animation(forKey: "hop") as? CAKeyframeAnimation
        if reduced {
            precondition(jump == nil)
        } else if reaction == .groove {
            precondition(jump?.duration == reaction.length && jump?.isAdditive == true)
            let heights = (jump?.values as? [NSNumber])?.map(\.doubleValue)
            precondition(heights == [0, -4.5, 0, -4.5, 0, -4.5, 0, -4.5, 0])
        } else if reaction == .bounce {
            precondition(jump?.keyTimes?.last?.doubleValue == 0.88)
            precondition(jump?.values?.count == 7 && jump?.timingFunctions?.count == 6)
        }
        print(reduced, reaction.rawValue)
        snapshot(rig.root)
    }
    let rig = NotchMascotRig()
    rig.reduceMotion = reduced
    rig.configure(look: .standard, size: 18, contentsScale: 2)
    for mood in NotchMascotMood.allCases {
        rig.setMood(mood, animated: true)
        rig.turn(to: .love, at: CACurrentMediaTime() + 5)
        precondition(rig.mood == mood)
        snapshot(rig.root)
        rig.reset(to: .idle)
    }
    rig.attend(to: CGPoint(x: 0.1, y: 0.06))
    snapshot(rig.root)
    rig.lookAhead(after: 0.25)
    snapshot(rig.root)
    rig.play(.glance)
    snapshot(rig.root)
    rig.attend(to: CGPoint(x: 0.25, y: -0.1), hold: 1)
    snapshot(rig.root)
    rig.playVisit(route, greeting: .happy, baseline: 8, stand: CGPoint(x: 3, y: 8),
                  start: CACurrentMediaTime() + 1, holdsEnd: true)
    let walk = rig.root.animation(forKey: "visit") as! CAKeyframeAnimation
    precondition(walk.values?.count == (reduced ? 2 : 3))
    precondition(walk.isRemovedOnCompletion == reduced)
    let points = (walk.values as? [NSValue])?.map(\.pointValue)
    let expected: [CGPoint] = reduced
        ? [CGPoint(x: 3, y: 8), CGPoint(x: 3, y: 8)]
        : [CGPoint(x: 1, y: 8), CGPoint(x: 3, y: 6), CGPoint(x: 5, y: 8)]
    precondition(points == expected)
    precondition((rig.root.animation(forKey: "visitFade") != nil) == reduced)
    snapshot(rig.root)
    rig.endVisit()
    precondition(!rig.isVisiting && rig.root.animation(forKey: "visitFade") == nil)
}
