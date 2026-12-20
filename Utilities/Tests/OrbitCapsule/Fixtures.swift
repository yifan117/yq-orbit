// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

enum NotchLayout { static let sectionTileHeight = 86, sectionSpacing = 8 }
enum NotchCompactActivity { case music, timer, downloads, agents, calendar, keepAwake, watch }
enum NotchActivityPickerLayout { static let horizontalInset: CGFloat = 24 }
enum NotchCapsuleLayout { static func availableWidth(_ layout: NotchGeometry) -> CGFloat { 120 } }
struct NotchDownloadService {
    struct Item { let name: String, active: Bool, completed: Bool }
    static let shared = NotchDownloadService()
    let items = [Item(name: "done", active: true, completed: true),
                 Item(name: "live", active: true, completed: false)]
}
enum NotchDownloadSupport {
    static func compactWing(for name: String?, in layout: NotchGeometry) -> CGFloat { name == "live" ? 55 : 0 }
}

// Record which geometry the service selected, leaving sizing to the layout tests.
struct NotchGeometry {
    var screen = CGRect(x: -500, y: 200, width: 300, height: 400)
    var cameraWidth: CGFloat = 180, compactSideRoom: CGFloat? = 80
    var isNotched = false, floats = true
    enum Selection: Equatable {
        case music, timer(Bool, CGFloat), calendar(Bool, Bool, CGFloat), download(CGFloat), watch(CGFloat), agent(CGFloat)
    }
    var selection: Selection?
    func selected(_ value: Selection) -> Self { var copy = self; copy.selection = value; return copy }
    var compactMusicGeometry: Self { selected(.music) }
    func compactTimerGeometry(showsDownloads: Bool, wing: CGFloat) -> Self { selected(.timer(showsDownloads, wing)) }
    func compactCalendarGeometry(wing: CGFloat, paired: Bool, showsJoin: Bool) -> Self {
        selected(.calendar(paired, showsJoin, wing))
    }
    func compactDownloadGeometry(wing: CGFloat) -> Self { selected(.download(wing)) }
    func compactWatchGeometry(wing: CGFloat) -> Self { selected(.watch(wing)) }
    func compactAgentGeometry(wing: CGFloat) -> Self { selected(.agent(wing)) }
    func frame(for size: CGSize) -> CGRect { CGRect(origin: screen.origin, size: size) }
    func activationArea(in size: CGSize, hasHeader: Bool, compactActivity: Bool) -> CGRect {
        CGRect(x: 3, y: 4, width: compactActivity ? 40 : size.width, height: 6)
    }
}

final class Capsule {
    typealias DispatchQueue = Clock.DispatchQueue
    typealias DispatchTime = Clock.Deadline
    func CACurrentMediaTime() -> Double { DispatchQueue.main.now }

    var geometry = NotchGeometry()
    var showsCompactActivityPicker = false, calendarStripShowsJoin = true
    func calendarStripWing(for companion: NotchCompactActivity?, in layout: NotchGeometry, showsJoin: Bool) -> CGFloat {
        showsJoin ? 64 : 31
    }
    func timerStripWing(for companion: NotchCompactActivity?, in layout: NotchGeometry) -> CGFloat { 47 }
    func keepAwakeStripWing(in layout: NotchGeometry) -> CGFloat { 30 }
    func watchStripWing(in layout: NotchGeometry) -> CGFloat { 32 }
    func agentStripWing(in layout: NotchGeometry) -> CGFloat { 33 }
    var compactActivity: NotchCompactActivity?
    var compactActivityIsVisible = false, noticeExpanded = false
    var compactActivityGeometry = NotchGeometry()
    var stripNotice: Bool?, captureControls: Bool?
    var surfaceSize = CGSize(width: 200, height: 30)
    var running = true, suspended = false, expanded = false, peeking = false, dragPlaceholder = false

    struct Panel {
        var isVisible = true, ignoresMouseEvents = false
        let frame = CGRect(x: 13, y: 100, width: 400, height: 200)
        func convertPoint(toScreen p: CGPoint) -> CGPoint { CGPoint(x: 13 + p.x, y: 100 + p.y) }
    }
    struct Host {
        func containsHover(_ p: CGPoint) -> Bool { p.x == 0 }
        func containsSurface(_ p: CGPoint) -> Bool { p.x >= 13 }
    }
    struct NSEvent {
        static var mouseLocation = CGPoint.zero
        var locationInWindow = CGPoint(x: 0, y: 159)
        var scrollingDeltaY: CGFloat = -12, timestamp: Double = 1
        var hasPreciseScrollingDeltas = true
        var phase: AppKit.NSEvent.Phase = .changed, momentumPhase: AppKit.NSEvent.Phase = []
        var modifierFlags: AppKit.NSEvent.ModifierFlags = []
    }
    var showingSections = true, trackingMenu = false
    let expandedGeometry = (headerTopInset: CGFloat(4), headerRowHeight: CGFloat(36))
    var sectionScroll = NotchSectionScroll(), rows = [Int]()
    func scrollSections(by n: Int) { rows.append(n) }
    var panel: Panel? = Panel(), windowHost: Host? = Host()
    enum NotchSupport { static func closeDelay() -> Double { 1 } }
    var heldDrag = false, pinned = false, keepsWorkingSurface = false, collapsed = false
    var shelfDragExitWork: DispatchWorkItem?
    func pointerOverChildWindow(_ p: CGPoint) -> Bool { p.x == 1 }
    func collapse() { precondition(!heldDrag); collapsed = true }

    struct NotchNotice {
        enum Event { case track }
        let event: Event, title: String, detail: String, symbol: String
    }
    final class NotchMusicService {
        static let shared = NotchMusicService()
        struct Playback { let isPlaying: Bool, track: (title: String?, artist: String?) }
        var playback: Playback?
    }
    var trackWork: DispatchWorkItem?, heldMusic: String?, presentedMusic: String?, notice: NotchNotice?
    var awaitsTrackNotice = false, refreshes = 0
    func show(_ banner: NotchNotice) { precondition(trackWork == nil); notice = banner }
    func fitNamedMusicStrip() {}
    func syncMenuSpaceMonitoring() {}
    func refreshPresentation() { refreshes += 1 }

    enum NSWorkspace {
        struct Workspace { var accessibilityDisplayShouldReduceMotion = false }
        static var shared = Workspace()
    }
    enum NotchMascotSupport {
        static var on = true, enabled = true, hiding = false
        static var pace = NotchMascotVisitFrequency.normal
        static let welcomeDelay = 1.0, hideDelay = 12.0, hideRetry = 0.5
        static func isEnabled() -> Bool { on }
        static func visits() -> Bool { enabled }
        static func visitFrequency() -> NotchMascotVisitFrequency { pace }
        static func nextVisitDelay(_ requested: NotchMascotVisitFrequency? = nil) -> Double {
            (requested ?? pace).delay.lowerBound
        }
        static func side() -> Int { 0 }
        static func hidesWhenIdle() -> Bool { hiding }
    }
    enum Content { case none, other }
    var idleContent = Content.none
    var mascotVisitsWereOn = false, mascotInBar = false, mascotRestsInView = true, mascotTucked = false
    var mascotOn = true, mascotHidesAtSync: Bool?, mascotFrequencyAtSync: NotchMascotVisitFrequency?
    var mascotVisit: NotchMascotVisit?, mascotVisitWork: DispatchWorkItem?, nextMascotVisitWork: DispatchWorkItem?
    var mascotTuckWork: DispatchWorkItem?, mascotSideAtSync = 0, mutations = 0
    var visits = [(Double, NotchMascotMood?)](), tucks = [(Double, Bool)]()
    func canHostMascotVisit(returning: Bool = false) -> Bool { returning || !mascotInBar }
    func setMascotVisit(_ visit: NotchMascotVisit?) { mascotVisit = visit }
    func syncMascotSide() { mascotVisit = visit(.cross) }
    func visit(_ kind: NotchMascotVisit.Kind) -> NotchMascotVisit {
        NotchMascotVisit(id: UUID(), kind: kind, greeting: .idle, start: CACurrentMediaTime())
    }
    func scheduleMascotVisit(after delay: Double, greeting: NotchMascotMood? = nil) {
        visits.append((delay, greeting))
        nextMascotVisitWork = DispatchWorkItem {}
    }
    func scheduleMascotTuck(after delay: Double, now: Bool = false) {
        tucks.append((delay, now))
        mascotTuckWork = DispatchWorkItem {}
    }
    func stageMascotTuck() -> Bool { false }
    func untuckMascot() { mascotTucked = false }
    func mutatePresentation(_ change: () -> Void) { change(); mutations += 1 }

    // Record shutdown order including callbacks and observers.
    static var log = [String]()
    struct Tool {
        let name: String
        func unregister() { Capsule.log.append(name) }
        func stop() { Capsule.log.append(name) }
        func close() { Capsule.log.append(name) }
        func syncWithPreferences() { Capsule.log.append(name) }
        func removeObserver(_ token: Int) { Capsule.log.append("observer \(token)") }
    }
    enum AppFeature {
        case mixer, brightness, shelf
        var isAvailable: Bool { self != .brightness }
    }
    enum NotchLyricsService { static let shared = Tool(name: "lyrics") }
    enum NotchFileToolsService { static let shared = Tool(name: "files") }
    enum AgentUsageService { static let shared = Tool(name: "agents") }
    enum NotchTimerService { static let shared = Tool(name: "timer") }
    enum NotchAccessoryService { static let shared = Tool(name: "accessory") }
    enum NotchWatchService { static let shared = Tool(name: "watch") }
    enum NotchLockScreenService { static let shared = Tool(name: "lock") }
    enum PreciseVolumeRollerService { static let shared = Tool(name: "mixer") }
    enum BrightnessService { static let shared = Tool(name: "brightness") }
    enum ShelfService { static let shared = Tool(name: "shelf") }
    struct NotchSessionState { var active = false }
    var session = NotchSessionState(active: true)
    var preferenceSyncWork: DispatchWorkItem?, shortcutRegistrationFailed = true
    var hotkey = Tool(name: "keys"), observers = [(Tool(name: "center"), 1)]
    var captureControlsCancel: (() -> Void)?, captureFallback: (() -> Void)?, captureClose: (() -> Void)?
    func endCaptureControls() { Self.log.append("controls"); captureControlsCancel = nil }
    func clearCapture() { Self.log.append("clear"); captureFallback = nil; captureClose = nil }
    func tearDownPresentation() { Self.log.append("presentation") }
}
