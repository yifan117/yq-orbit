// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import ApplicationServices
import Foundation
import QuartzCore

// Shadow the two window-server entry points. No application is queried.
private var rows: [[String: Any]]?
private func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ id: CGWindowID) -> CFArray? {
    rows.map { $0 as CFArray }
}

enum NotchAppFullscreen {
    // Insert AppFullscreen
}

final class NotchStatusItemOwners {
    struct App { let processIdentifier: pid_t }
    enum NSWorkspace {
        static let shared = NSWorkspace.self
        static let runningApplications = [App(processIdentifier: 7)]
    }
    struct Date {
        static var age: TimeInterval = 0
        func timeIntervalSince(_ other: Date) -> TimeInterval { Self.age }
    }
    final class Queue {
        var submissions = 0
        func async(_ search: @escaping () -> Void) { submissions += 1 }
    }
    // Constants MenuBarSpace
    private let lock = NSLock(), queue = Queue(), searchedAt = Date()
    private var searchedRunning: Set<pid_t> = [7]
    private var searching = false
    private let discovery = Discovery()
    private func search() { fatalError("Do not query Accessibility") }
    // Insert MenuBarSpace

    func check(_ suite: TestSuite) {
        Date.age = 15
        suite.expect(currentOwners() != nil && queue.submissions == 0, "the snapshot is valid at the refresh boundary")
        Date.age = 15.1
        suite.expect(currentOwners() != nil && queue.submissions == 1, "refresh serves a matching snapshot")
        searching = false
        searchedRunning = [9]
        Date.age = 3
        suite.expect(currentOwners() == nil && queue.submissions == 1, "changed owners fail closed during cooldown")
        Date.age = 3.1
        suite.expect(currentOwners() == nil && currentOwners() == nil && queue.submissions == 2,
                     "one outstanding search per changed process set")
    }
}

final class Watch {
    struct NSRunningApplication {
        init?(processIdentifier: pid_t) { if processIdentifier != 7 { return nil } }
        let localizedName = "Running"
    }
    enum NotchService {
        static let shared = NotchService.self
        static var expanded = true
    }
    enum NotchWatchSupport {
        // Constants WatchSupport
    }
    private var isActive = true, pageVisible = true, generation = UUID()
    private var loop: Task<Void, Never>?
    private var reads = 0
    private var duringRead: (() -> Void)?
    @MainActor private func read() async { reads += 1; duringRead?() }
    // Insert WatchService

    @MainActor func check(_ suite: TestSuite) async {
        suite.expect(NotchAppFullscreen.onScreenWindows() == nil, "missing window list differs from no matches")
        let rect = CGRect(x: 0, y: 0, width: 90, height: 70)
        func row(_ id: Int, _ bounds: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowBounds as String: bounds.dictionaryRepresentation,
             kCGWindowOwnerPID as String: NSNumber(value: 7), kCGWindowLayer as String: 0, kCGWindowOwnerName as String: "Fallback"]
        }
        rows = [row(8, .zero), [:], row(1, rect)]
        suite.expect(NotchAppFullscreen.onScreenWindows()?.map(\.number) == [8, 1]
                     && NotchAppFullscreen.onScreenWindows(ownerPID: 9) == [], "skip bad rows without changing order")
        let info = Self.windowInfo(1)
        suite.expect(info?.appName == "Running" && info?.title == nil && info?.onScreen == false,
                     "prefer running app names and default missing metadata")
        rows = [row(1, .zero), row(1, rect)]
        suite.expect(Self.windowInfo(1) == nil, "reject an empty first match even with duplicate IDs")
        var fallback = row(4, rect)
        fallback[kCGWindowOwnerPID as String] = NSNumber(value: 3)
        fallback[kCGWindowName as String] = ""
        fallback[kCGWindowIsOnscreen as String] = true
        rows = [fallback]
        let alternate = Self.windowInfo(4)
        suite.expect(alternate?.appName == "Fallback" && alternate?.title == nil && alternate?.onScreen == true,
                     "fallback name survives a missing app and a blank title")

        let request = generation
        let visible = await readAndSchedule(request)
        NotchService.expanded = false
        let background = await readAndSchedule(request)
        suite.expect(visible == 1 && background == 2, "expanded watch pages read at the foreground cadence")
        duringRead = { [weak self] in self?.cancelLoop() }
        let replaced = await readAndSchedule(request)
        let stale = await readAndSchedule(request)
        suite.expect(replaced == nil && stale == nil && reads == 3, "replacement stops both rescheduling and stale reads")
        restartLoop()
        let old = loop
        restartLoop()
        let current = loop
        await old?.value
        await current?.value
        suite.expect(old?.isCancelled == true && reads == 4 && loop == nil,
                     "only the latest main-actor task reads and cancellation during that read retires it")
    }
}

final class MascotHost {
    struct Mascot {
        enum Reaction { case love }
        let root = CALayer(), size: CGFloat = 20
        var isVisiting = false, reactions = 0
        mutating func react(_ reaction: Reaction, lift: CGFloat) { reactions += 1 }
    }
    enum NotchMascotReactionGate {
        // Constants MascotSupport
    }
    enum NotchSupport { static func usesHapticFeedback() -> Bool { false } }
    enum NSHapticFeedbackManager {
        enum Event { case generic, now }
        static let defaultPerformer = NSHapticFeedbackManager.self
        static func perform(_ event: Event, performanceTime: Event) { fatalError("Haptics disabled") }
    }
    enum DispatchQueue {
        static let main = DispatchQueue.self
        static func asyncAfter(deadline: DispatchTime, execute: DispatchWorkItem) {}
    }
    private var time = 30.0, lastPetting = 0.0
    private func CACurrentMediaTime() -> Double { time }
    private var pettingWork: DispatchWorkItem?
    private let stage = CALayer(), visibilityMask = CAShapeLayer()
    private var mascot = Mascot()
    private var placement: (center: CGPoint?, visible: [CGRect]?) = (nil, nil)
    private let bounds = CGRect(x: 5, y: 3, width: 80, height: 40)
    private let figureShift: CGFloat = 4
    // Insert MascotView

    func check(_ suite: TestSuite) {
        applyPlacement()
        suite.expect(stage.position == CGPoint(x: 45, y: 23) && mascot.root.position == CGPoint(x: 45, y: 19),
                     "only the figure shifts from a nonzero bounds midpoint")
        placement = (CGPoint(x: 12, y: 20), [bounds, bounds.offsetBy(dx: 100, dy: 0)])
        applyPlacement()
        suite.expect(mascot.root.position == CGPoint(x: 12, y: 16) && stage.mask === visibilityMask
                     && visibilityMask.path?.contains(CGPoint(x: 130, y: 20)) == true, "explicit centre and disjoint visibility")
        placement.visible = []
        applyPlacement()
        suite.expect(stage.mask === visibilityMask && visibilityMask.path?.isEmpty == true, "empty clip hides everything")
        placement.visible = nil
        applyPlacement()
        suite.expect(stage.mask == nil, "nil clip removes the mask")

        let corner = CGPoint(x: 25, y: 29)
        notePetting(at: corner)
        suite.expect(pettingWork == nil, "repeat interval is exclusive")
        time += 1
        notePetting(at: corner)
        let pending = pettingWork
        notePetting(at: mascot.root.position)
        suite.expect(pending != nil && pettingWork === pending, "corners count and motion inside preserves dwell")
        notePetting(at: CGPoint(x: 25.01, y: 29))
        suite.expect(pending?.isCancelled == true && pettingWork == nil, "leaving by a fraction cancels dwell")
        notePetting(at: corner)
        pettingWork?.perform()
        notePetting(at: corner)
        suite.expect(mascot.reactions == 1 && pettingWork == nil, "completed dwell starts the cooldown")
    }
}

struct Home {
    struct NotchBand { var besideCamera = false, leadingRoom: CGFloat = 424 }
    enum NotchSupport {
        struct Control { let isLevel: Bool }
        static func controls() -> [Control] {
            [Control(isLevel: false)] + Array(repeating: Control(isLevel: true), count: 3)
        }
    }
    enum Module { case controls, music }
    struct Service {
        var selected = Module.controls, showingSections = false, modules = [Module.controls]
    }
    var service = Service(), showsDetail = false
    // Insert View

    mutating func check(_ suite: TestSuite) {
        var band = NotchBand()
        suite.expect(homeFeedbackWidth(in: band) == 160, "three levels fit at the minimum reading width")
        band.leadingRoom -= 0.5
        suite.expect(homeFeedbackWidth(in: band) == nil, "a narrower row cannot displace the levels")
        band.leadingRoom = 500
        band.besideCamera = true
        suite.expect(homeFeedbackWidth(in: band) == nil, "camera-separated controls never yield a full row")
        band.besideCamera = false
        showsDetail = true
        suite.expect(homeFeedbackWidth(in: band) == nil, "a detail page does not reserve home feedback space")
        showsDetail = false
        service.modules = []
        suite.expect(homeFeedbackWidth(in: band) == nil, "no active modules means no home levels")
    }
}

struct Setup {
    // Constants WatchView
    enum AppFeature {
        static let notchWatch = AppFeature.self
        static var isAvailable = false
    }
    var enabled = false
    struct Permissions { var screenRecording = false }
    var permissions = Permissions()
    // Insert WatchView

    mutating func check(_ suite: TestSuite) {
        suite.expect(setupStep == .unavailable, "unavailable features do not offer a toggle")
        AppFeature.isAvailable = true
        suite.expect(setupStep == .enable, "enable before requesting permission")
        enabled = true
        suite.expect(setupStep == .requestPermission, "permission precedes area selection")
        permissions.screenRecording = true
        suite.expect(setupStep == .chooseArea, "a grant offers area selection")
    }
}

final class PanelHost: NSObject {
    enum AnyView { case black; init(_ value: AnyView) { self = value } }
    typealias Color = AnyView
    typealias NotchBackdropPresentation = Bool
    typealias NotchQuickAccessMotion = Bool
    struct NotchGeometry {
        var screen = CGRect(x: -80, y: 0, width: 300, height: 200)
        let floatingGap = 4
        func frame(for size: CGSize) -> CGRect { CGRect(origin: screen.origin, size: size) }
    }
    struct NSAppearance { enum Name { case darkAqua }; init(named: Name) {} }
    class NotchCanvas {
        init(content: AnyView, background: (Bool) -> AnyView, size: CGSize) {}
        var islandMinX: ((CGSize) -> CGFloat?)?, stageCentreX: (() -> CGFloat?)?, fileDropEnded: (() -> Void)?
        var offset: CGFloat = 3
        func convert(_ p: CGPoint, to: Any?) -> CGPoint { CGPoint(x: offset, y: 0) }
        func setFloatingGap(_ gap: Int) {}
        func layoutSubtreeIfNeeded() {}
    }
    class NotchQuickAccessContainer {
        init(canvas: NotchCanvas, content: (Bool, Bool) -> AnyView) {}
    }
    class NotchPanel {
        enum Style { case borderless, nonactivatingPanel, buffered, clear, none }
        static let normalLevel = 1, overlayCollectionBehavior = 2
        var frame: CGRect
        init(contentRect: CGRect, styleMask: [Style], backing: Style, defer: Bool) { frame = contentRect }
        var isOpaque = true, hasShadow = true, hidesOnDeactivate = true, isReleasedWhenClosed = true
        var backgroundColor = Style.clear, animationBehavior = Style.none, appearance: NSAppearance?
        var level = 0, collectionBehavior = 0, contentView: AnyObject?, visibilityDidChange: (() -> Void)?
        var isVisible = true, attachedSheet: Int?, isKeyWindow = true
        func setFrame(_ rect: CGRect, display: Bool) { frame = rect }
        func orderOut(_ sender: Any?) { isVisible = false }
    }
    class NotchFrameProbe {
        static func matches(_ left: CGRect, _ right: CGRect) -> Bool { left == right }
        static func overviewIsVisible(on screen: CGRect) -> Bool { false }
        var onProbe: (() -> Void)?, count = 0
        func serverAnimatesFrames(level: Int, screen: CGRect) -> Bool { count += 1; onProbe?(); return true }
    }
    struct Space { func add(_ panel: NotchPanel) {} }
    enum CATransaction { static func flush() {} }
    let targetSize: CGSize, panel: NotchPanel, canvas: NotchCanvas, quickAccessContainer: NotchQuickAccessContainer?
    var currentGeometry: NotchGeometry, appliedFrame = CGRect.zero, overlaySpace: Space?
    var concealedForFrameChange = false, restoresKeyAfterFrameChange = false, concealedForMissionControl = false
    var animationGeneration = 1, concealedFrameChanges = 0, frameProbe: NotchFrameProbe?
    func pixelAligned(_ frame: CGRect) -> CGRect { frame }
    func islandMinX(_ size: CGSize) -> CGFloat { 0 }
    func fileDropDidEnd() {}
    func syncMissionControlMonitoring() {}
    // Insert WindowHost

    func check(_ suite: TestSuite) {
        suite.expect(panel.contentView === canvas && appliedFrame == panel.frame && !panel.isOpaque
                     && !panel.hasShadow && !panel.isReleasedWhenClosed && panel.collectionBehavior == 2,
                     "the transparent canvas is installed at the initial frame")
        suite.expect(canvas.stageCentreX?() == 147, "the centre accounts for the canvas origin")
        panel.frame.origin.x += 10
        canvas.offset += 2
        suite.expect(canvas.stageCentreX?() == 135, "the callback follows both offsets after relocation")
        let frame = CGRect.zero
        let probe = NotchFrameProbe()
        frameProbe = probe
        suite.expect(!concealForFrameChange(to: frame, generation: 1) && probe.count == 0,
                     "desktop frame changes avoid probing")
        concealedForMissionControl = true
        panel.attachedSheet = 1
        suite.expect(!concealForFrameChange(to: frame, generation: 1) && probe.count == 0, "an attached sheet wins")
        panel.attachedSheet = nil
        suite.expect(!concealForFrameChange(to: panel.frame, generation: 1) && probe.count == 0, "skip unchanged frames")
        probe.onProbe = { [weak self] in self?.animationGeneration += 1 }
        suite.expect(!concealForFrameChange(to: frame, generation: 1) && panel.isVisible && probe.count == 1,
                     "a synchronous newer resize supersedes the probing request")
        probe.onProbe = nil
        suite.expect(concealForFrameChange(to: frame, generation: 2) && !panel.isVisible && restoresKeyAfterFrameChange
                     && !concealForFrameChange(to: frame, generation: 2) && concealedFrameChanges == 1,
                     "only the first valid request owns concealment and key restoration")
    }
}

@main enum GeometryTests {
    @MainActor static func main() async {
        let suite = TestSuite()
        OrbitGeometryRegressionTests.run(suite)
        NotchStatusItemOwners().check(suite)
        let watch = Watch(), mascot = MascotHost()
        await watch.check(suite)
        mascot.check(suite)
        var home = Home()
        home.check(suite)
        var setup = Setup()
        setup.check(suite)
        let panel = PanelHost(content: .black, geometry: .init(), size: CGSize(width: 90, height: 50))
        panel.check(suite)
        let quick = PanelHost(content: .black, geometry: .init(), size: .zero, quickAccess: { _, _ in .black })
        suite.expect(quick.quickAccessContainer != nil && quick.panel.contentView === quick.quickAccessContainer,
                     "quick access wraps the canvas when supplied")
        suite.finish()
    }
}
