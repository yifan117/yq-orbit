// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation
import CoreGraphics

struct Deadline {
    var seconds: Double
    static func now() -> Self { .init(seconds: 0) }
    static func + (lhs: Self, rhs: Double) -> Self { .init(seconds: lhs.seconds + rhs) }
}

final class DispatchQueue {
    static let main = DispatchQueue()
    var delayed: [(Deadline, DispatchWorkItem)] = []
    var jobs: [() -> Void] = []
    func async(_ block: @escaping () -> Void) { jobs.append(block) }
    func asyncAfter(deadline: Deadline, execute work: DispatchWorkItem) { delayed.append((deadline, work)) }
    func runNext() { jobs.removeFirst()() }
    func expire() {
        let (_, work) = delayed.removeFirst()
        if !work.isCancelled { work.perform() }
    }
}

enum NSWorkspace {
    struct Owner { let processIdentifier: pid_t }
    final class Workspace { var menuBarOwningApplication: Owner? }
    static let shared = Workspace()
}
enum NSApp { static var isActive = false }
func getpid() -> pid_t { 77 }
struct NSScreen {
    var frame: CGRect
    static var screens = [NSScreen(frame: CGRect(x: 0, y: 0, width: 800, height: 600))]
}
enum NotchMenuBarSpace {
    static var reads: [(pid_t, CGFloat, Int)] = []
    static func measure(pid: pid_t, geometry: Geometry, primaryTop: CGFloat, ownWindow: Int) -> CGFloat? {
        reads.append((pid, primaryTop, ownWindow))
        return CGFloat(pid)
    }
}

struct NSEvent {
    struct Flags: OptionSet {
        var rawValue: Int
        static let shift = Self(rawValue: 1), command = Self(rawValue: 2)
        static let option = Self(rawValue: 4), control = Self(rawValue: 8)
    }
    enum Phase { case began, changed, ended, cancelled }
    var keyCode: UInt16 = 0
    var modifierFlags: Flags = []
    var locationInWindow = CGPoint(x: 50, y: 25)
    var scrollingDeltaX: CGFloat = 0, scrollingDeltaY: CGFloat = 0
    var timestamp: Double = 1
    var phase: Set<Phase> = [.began], momentumPhase: Set<Phase> = []
    var hasPreciseScrollingDeltas = true, isDirectionInvertedFromDevice = true
}
class NSView {
    var superview: NSView?
    func hitTest(_ point: CGPoint) -> NSView? { self }
}
class NSControl: NSView {}
class NotchActivationButton: NSControl {}
class NSScrollView: NSView {}
class NSTextView: NSView {
    func hasMarkedText() -> Bool { true }
}
final class Panel {
    let windowNumber = 31
    let frame = CGRect(x: 20, y: 40, width: 100, height: 100)
    var firstResponder: AnyObject?
    var contentView: NSView? = NSView()
    func convertPoint(toScreen p: CGPoint) -> CGPoint { CGPoint(x: frame.minX + p.x, y: frame.minY + p.y) }
}
struct Host {
    func contains(_ point: CGPoint) -> Bool { CGRect(x: 20, y: 40, width: 100, height: 100).contains(point) }
}
enum NotchModule { case music, system, files, timer }
enum NotchLayout { static let headerHeight: CGFloat = 20 }
struct Geometry {
    var screen = CGRect(x: 0, y: 0, width: 900, height: 700)
    var sectionColumns = 2
    var headerTopInset: CGFloat = 5, headerRowHeight: CGFloat = 20
    var pageTopInset: CGFloat = 10, safeContentTop: CGFloat = 15
}
final class NotchMusicService {
    static let shared = NotchMusicService()
    var skips: [Bool] = []
    func skipFromGesture(forward: Bool) { skips.append(forward) }
}
final class Island {
    var geometry = Geometry(), expandedGeometry = Geometry()
    var panel: Panel? = Panel()
    var windowHost: Host? = Host()
    let menuSpaceQueue = DispatchQueue()
    var menuSpaceTimer: Bool? = true
    var menuSpaceReading = false, menuSpaceGeneration = 0
    var results: [CGFloat?] = []
    func applyMenuSpace(_ room: CGFloat?) { results.append(room) }

    var showingSections = false, sectionQuery = ""
    var filteredSections: [NotchModule] = [.music, .system, .files, .timer]
    var highlightedSection: NotchModule?
    var selections: [NotchModule] = []
    func select(_ module: NotchModule) { selections.append(module) }

    var gesture = NotchGestureSupport()
    var running = true, suspended = false, trackingMenu = false, heldDrag = false
    var captureControls: Bool?, selectedMetric: Bool?
    var expanded = true, peeking = false, showingAppPanel = false, showingCommandBar = false
    var modules: [NotchModule] = [.music, .files]
    var selected = NotchModule.music
    var compactMusicIsVisible = false
    var steps: [Bool] = []
    func open() { expanded = true }
    func collapse() { expanded = false }
    func stepPanel(backwards: Bool) { steps.append(backwards) }
}
