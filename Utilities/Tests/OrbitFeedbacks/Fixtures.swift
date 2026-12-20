// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CoreImage

// Run delayed work by hand so no wall-clock or UI activity affects the gate.
final class Mascot {
    enum Reaction { case groove, bounce }
    enum Activity { case timer, music }
    struct Visit {
        struct Kind { let watchesTimer: Bool }
        let kind: Kind
    }
    struct NotchMascotReactionEvent {
        let id: UUID
        let reaction: Reaction
        let start: Double
    }
    enum NotchMascotSupport {
        static var enabled = true
        static func reacts() -> Bool { enabled }
    }
    enum NotchMascotMotion { static let restCrossfade = 0.5 }
    struct Gate {
        var allowed = true
        var attempts = 0
        mutating func admits(_ reaction: Reaction, at time: Double) -> Bool {
            attempts += 1
            return allowed
        }
    }
    final class Host {
        var bridge: (UUID, CGFloat)?
        func reactMascotBridge(_ event: NotchMascotReactionEvent, lift: CGFloat) {
            bridge = (event.id, lift)
        }
    }
    final class DispatchQueue {
        static let main = DispatchQueue()
        struct Deadline {
            let delay: Double
            static func now() -> Self { Self(delay: 0) }
            static func + (lhs: Self, rhs: Double) -> Self { Self(delay: lhs.delay + rhs) }
        }
        var scheduled: (Deadline, DispatchWorkItem)?
        func asyncAfter(deadline: Deadline, execute work: DispatchWorkItem) { scheduled = (deadline, work) }
    }

    var now = 10.0
    func CACurrentMediaTime() -> Double { now }
    var mascotVisit: Visit?
    var compactActivity: Activity?
    var pendingMascotReaction: (reaction: Reaction, deadline: Double, notBefore: Double)?
    var mascotReactionFlushWork: DispatchWorkItem?
    var canHost = true
    func canHostMascotVisit() -> Bool { canHost }
    var mascotRestsInView = false
    var mascotBridging = false
    var mascotRestedInView = false
    var mascotBackAtRest = 10.0
    var mascotReactionGate = Gate()
    var lastMascotGroove = 0.0
    var mascotReaction: NotchMascotReactionEvent?
    var windowHost: Host? = Host()
    let mascotBridgeLift: CGFloat = 7
    var mascotJustRested = false
    var cameo: (Reaction, Bool)?
    func endMascotCountdown(retreating: Bool) { if !retreating { mascotVisit = nil } }
    func beginMascotCameo(_ reaction: Reaction, lingering: Bool) { cameo = (reaction, lingering) }

    static func run(_ suite: TestSuite) {
        let m = Mascot()
        m.mascotVisit = Visit(kind: .init(watchesTimer: true))
        m.compactActivity = .timer
        m.flushMascotReaction()
        suite.expect(m.mascotVisit != nil, "a visible timer keeps its watcher")
        m.compactActivity = .music
        m.flushMascotReaction()
        suite.expect(m.mascotVisit == nil, "leaving the timer ends a watch even with no reaction pending")

        m.pendingMascotReaction = (.groove, 9, 0)
        m.flushMascotReaction()
        suite.expect(m.pendingMascotReaction == nil && m.mascotReactionGate.attempts == 0, "expired reaction")
        NotchMascotSupport.enabled = false
        m.pendingMascotReaction = (.groove, 20, 11)
        m.flushMascotReaction()
        NotchMascotSupport.enabled = true
        suite.expect(m.pendingMascotReaction == nil && m.mascotReactionFlushWork == nil, "disabled reactions drop")

        m.canHost = false
        m.pendingMascotReaction = (.bounce, 20, 12)
        m.flushMascotReaction()
        let first = m.mascotReactionFlushWork
        m.pendingMascotReaction = (.groove, 13, 13)
        m.flushMascotReaction()
        let scheduled = DispatchQueue.main.scheduled
        suite.expect(first?.isCancelled == true && scheduled?.0.delay == 3, "latest delay replaces the old work")
        m.now = 13
        scheduled?.1.perform()
        suite.expect(m.mascotReactionFlushWork == nil && m.pendingMascotReaction != nil
                     && m.mascotReactionGate.attempts == 0, "a blocked host keeps the pending reaction")
        m.canHost = true
        m.mascotJustRested = true
        m.flushMascotReaction()
        suite.expect(m.cameo?.0 == .groove && m.cameo?.1 == true && m.lastMascotGroove == 13
                     && m.pendingMascotReaction == nil, "a groove can linger at the exact deadline")

        let rest = Mascot()
        rest.mascotRestsInView = true
        rest.pendingMascotReaction = (.bounce, 10, 10)
        rest.flushMascotReaction()
        suite.expect(rest.mascotReactionFlushWork == nil && rest.pendingMascotReaction != nil,
                     "wait for the first resting frame")
        rest.mascotRestedInView = true
        rest.flushMascotReaction()
        suite.expect(rest.pendingMascotReaction?.deadline == 11 && rest.pendingMascotReaction?.notBefore == 10.5
                     && DispatchQueue.main.scheduled?.0.delay == 0.5, "crossfade extends short patience")
        rest.now = 10.5
        DispatchQueue.main.scheduled?.1.perform()
        suite.expect(rest.mascotReaction?.start == 10.5 && rest.mascotReaction?.reaction == .bounce
                     && rest.cameo == nil, "play at rest as soon as the fade finishes")

        let bridge = Mascot()
        bridge.mascotRestsInView = true
        bridge.mascotBridging = true
        bridge.pendingMascotReaction = (.groove, 20, 0)
        bridge.mascotReactionGate.allowed = false
        bridge.flushMascotReaction()
        suite.expect(bridge.pendingMascotReaction == nil && bridge.lastMascotGroove == 0
                     && bridge.mascotReaction == nil, "rejection consumes the request without a cooldown")
        bridge.mascotReactionGate.allowed = true
        bridge.pendingMascotReaction = (.groove, 20, 0)
        bridge.flushMascotReaction()
        suite.expect(bridge.windowHost?.bridge?.0 == bridge.mascotReaction?.id
                     && bridge.windowHost?.bridge?.1 == 7 && bridge.lastMascotGroove == 10,
                     "bridge and strip share one event before the resting frame")
    }
}

enum Strip {
    static let rectifyContext = CIContext(options: [.useSoftwareRenderer: true])

    static func run(_ suite: TestSuite) {
        func sample(_ width: Int, _ height: Int, inset: Int = 0, alpha: CGFloat = 1) -> CGImage {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(gray: 1, alpha: alpha)
            context.fill(CGRect(x: inset, y: inset, width: width - 2 * inset, height: height - 2 * inset))
            return context.makeImage()!
        }
        suite.expect(rectifiedStripCapture(sample(16, 40)) == nil, "too narrow to rectify")
        suite.expect(rectifiedStripCapture(sample(64, 48, alpha: 0.9)) == nil, "ignore translucent artwork")
        suite.expect(rectifiedStripCapture(sample(24, 24, inset: 5)) == nil, "reject tiny corrected extents")
        let small = rectifiedStripCapture(sample(90, 60, inset: 5))
        suite.expect(small.map { (230...244).contains($0.width) && (140...154).contains($0.height) } == true,
                     "crop padding before the threefold upscale")
        let portrait = rectifiedStripCapture(sample(100, 480))
        suite.expect(portrait.map { (899...901).contains($0.height) && $0.width < 200 } == true,
                     "the longer side limits magnification")
        let wide = rectifiedStripCapture(sample(1000, 50))
        suite.expect(wide.map { $0.width > 990 && $0.height < 52 } == true, "never shrink large previews")
    }
}

let suite = TestSuite()
Mascot.run(suite)
Strip.run(suite)
suite.finish()
