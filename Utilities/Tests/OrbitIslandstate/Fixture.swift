// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import AppKit

struct Language { func formattingLocale() -> Locale { Locale(identifier: "en_AU") } }
struct L10n {
    static let shared = Self()
    let language = Language(), s = Strings()
}
struct Strings {
    let volume = "Volume", pageTitle = "Pad", powerPluggedIn = "AC", onBattery = "Battery"
    let lowBattery = "Low", charged = "Full", charging = "Charging"
    let session = "Session", weekly = "Week", readoutLimit = "Limit", budgetTitle = "Budget", limitRenewed = "Reset"
    func costDescription(_ amount: String, partial: Bool) -> String { "Cost " + amount }
    func mutedVolumeDescription(percent: Int) -> String { "Muted" }
    func finished(_ name: String) -> String { name + " done" }
}
enum FeatureStrings {
    static func notch(_ language: Language) -> Strings { Strings() }
    static func brightness(_ language: Language) -> Strings { Strings() }
    static func scratchpad(_ language: Language) -> Strings { Strings() }
    static func notchAgents(_ language: Language) -> Strings { Strings() }
}
enum NotchAgentSupport {
    static func limitDisplay() -> Int { 1 }
    static func limitShare(_ window: AgentLimitWindow, display: Int, text: Strings) -> String { "Share" }
}
enum AgentFormat {
    static func duration(_ time: TimeInterval, locale: Locale, units: Int = 2) -> String { "\(Int(time))s" }
    static func cost(_ value: Double, partial: Bool = false) -> String { (partial ? "~" : "") + String(value) }
}
struct NotchNotice {
    enum Event {
        case volume, agents, battery, message
        var duration: Double { 5 }
    }
    var event: Event, title: String, detail: String, symbol: String
    var accessibilityDetail: String?, level: Double?, notificationID: UUID?, agent: AgentProvider?
    var mascot: NotchMascotReaction?, minimumPreviewWidth: CGFloat = 0
    var clickTarget: String { title }
}
enum NotchVolumeFeedbackTests {
    final class AppVolumeMixer {
        struct Output { var name: String, uid: String, isHeadphones: Bool }
        static var shared = AppVolumeMixer()
        var currentOutputDeviceUID: String?, outputDevices: [Output] = [], outputIsMonitorSpeakers = false
    }
    enum NotchAccessorySupport {
        enum Kind { case audio }
        static func symbol(for kind: Kind, name: String) -> String { name }
    }
}
enum NotchMascotSupport {
    static var enabled = true
    static func visits() -> Bool { enabled }
    static func greeting() -> NotchMascotMood { .happy }
    static func nextVisitDelay() -> Double { 8 }
}
enum Activity {
    case music, calendar, scratchpad
    func title(_ language: Language) -> String { "A" }
}
struct NotchGeometry {
    var screen = CGRect(x: -1000, y: 0, width: 1000, height: 600)
    let cameraWidth: CGFloat = 175, stripHeight: CGFloat = 24, menuBarHeight: CGFloat = 24
    var physicalCamera: CGRect?, restingCutout: CGRect?, floats = true
    func restingSize(showsContent: Bool) -> CGSize { CGSize(width: cameraWidth, height: stripHeight) }
}
enum NotchLayout { static let shoulder: CGFloat = 14, maximumCapsuleRadius: CGFloat = 28 }
enum NotchCapsuleLayout {
    static func captureSurface(geometry: NotchGeometry) -> CGSize { CGSize(width: 170, height: 32) }
}
enum NotchHoverEmphasis {
    static func size(from size: CGSize, geometry: NotchGeometry) -> CGSize { CGSize(width: size.width + 10, height: size.height) }
}
enum NotchContentTransition { case none, reveal, replace, depart, dismiss }
final class ScratchpadService {
    static let shared = ScratchpadService()
    var canCreatePad = false, canClosePad = true, names: [String] = []
    func createPad(defaultName: String) { names.append(defaultName) }
}
final class Options { var hasFocusedControl = false }
final class Host {
    var over = false, settled: (() -> Void)?
    func containsHover(_ point: CGPoint) -> Bool { over }
    func contains(_ point: CGPoint) -> Bool { over }
    func whenSettled(_ action: @escaping () -> Void) { settled = action }
}
final class Panel { var isVisible = true, attachedSheet: Bool?, windowNumber = 7 }
final class Sampler {
    var value = PowerReading()
    func sample() -> PowerReading { value }
}
enum NotchMenuBarSpace {
    static var last: CGRect?, result: [CGRect]?
    static func coveringStatusItems(_ frame: CGRect, screen: CGRect, barHeight: CGFloat, primaryTop: CGFloat,
                                    ownWindow: Int, physicalCamera: CGRect?, cutout: CGRect?) -> [CGRect]? {
        last = frame
        return result
    }
}
extension Notification.Name { static let menuPanelWillShow = Self("menu") }
enum DefaultsChangeObserver {
    static var fire: (() -> Void)?
    static func observe(_ handler: @escaping () -> Void) -> Int { fire = handler; return 1 }
}
struct SessionActivity {
    static let shared = Self()
    var isActive = true
}
enum DistributedNotificationCenter {
    static let center = NotificationCenter()
    static func `default`() -> NotificationCenter { center }
}
enum NotchSupport {
    static func hidesUntilHover() -> Bool { false }
    static func sanitizedHoverDelay(_ delay: Double) -> Double { delay }
}
enum DefaultsKey { case notchHoverDelay, notchHideInFullscreen }
struct UserDefaults {
    static var standard = Self()
    var enabled = false
    func bool(forKey key: DefaultsKey) -> Bool { enabled }
    func double(forKey key: DefaultsKey) -> Double { 1 }
}
typealias PreciseVolumeRollerService = BrightnessService

class Island {
    typealias DispatchQueue = Clock.DispatchQueue
    typealias Timer = Clock.Timer
    typealias RunLoop = Clock.RunLoop
    struct ProcessInfo {
        static var processInfo = Self()
        var isLowPowerModeEnabled = false
    }
    struct NSWorkspace {
        static var shared = Self()
        let notificationCenter = NotificationCenter()
        var accessibilityDisplayShouldReduceMotion = false
        static let accessibilityDisplayOptionsDidChangeNotification = Notification.Name("accessibility")
        static let activeSpaceDidChangeNotification = Notification.Name("space")
        static let didLaunchApplicationNotification = Notification.Name("launch")
        static let didTerminateApplicationNotification = Notification.Name("quit")
        static let didActivateApplicationNotification = Notification.Name("activate")
        static let willSleepNotification = Notification.Name("sleep"), didWakeNotification = Notification.Name("wake")
        static let screensDidSleepNotification = Notification.Name("off"), screensDidWakeNotification = Notification.Name("on")
        static let sessionDidResignActiveNotification = Notification.Name("leave")
        static let sessionDidBecomeActiveNotification = Notification.Name("arrive")
    }
    var running = true, suspended = false, expanded = false, peeking = false, dragPlaceholder = false, heldDrag = false
    var panel: Panel? = Panel(), windowHost: Host? = Host(), log: [String] = []
    var geometry = NotchGeometry(), compactActivities: [Activity] = [], compactActivity: Activity?, compactCompanion: Activity?
    var compactActivityCombinations: [(primary: Activity, companion: Activity)] = []
    var showsCompactActivityPicker = false, hoverEmphasized = false, fullscreenCompact = false
    var notice: NotchNotice?, noticeExpanded = false, inside = false, holdsNotification = true, canOpenNotificationOnHover = true
    var hoverWork: DispatchWorkItem?, noticeWork: DispatchWorkItem?, musicDepartureWork: DispatchWorkItem?
    var presentedMusic: String?, heldMusic: String?, departingMusic: String?, compactMusicIsVisible = false
    var captureControls: Options?, captureControlsWork: DispatchWorkItem?, captureSelectionInProgress = false
    var captureControlsCollapsed = false, trackingMenu = false, activityPickerMenuOpen = false
    var selected = Activity.scratchpad, selectedMetric: Int?, showingAppPanel = false, showingSections = false
    var detailHasPage = false, pageLayers: [Activity: () -> Void] = [:], scratchpadCloseSerial = 0
    var finds: [NSTextFinder.Action] = []
    var hiddenHoverMonitors: [Any] = [], screenEdgeClickMonitors: [Any] = []
    var watchesHiddenHover = true, hoverOpeningEnabled = true, screenEdgeClickArea: CGRect? = .zero
    var screenEdgePress: (area: CGRect, notice: NotchNotice?)?, stripNotice: NotchNotice?
    var displayID: CGDirectDisplayID? = 1, showsOnAllDisplays = true, canFollowPointer = true
    var hiddenByFullscreenSpace = false, hiddenInFullscreen = false, hiddenUntilHover = false, displayHasMenuBar = true
    var statusItemOverlapTimer: Timer?, hostedStatusTimer: Timer?, menuSpaceTimer: Timer?
    var hostedStatusFrames: [Int: [CGRect]] = [:], hostedStatusGeneration = 0, lastHostedStatusRead = 0.0
    var statusItemOverlapScreen: CGRect?, statusItemOverlapHold: CGRect?, restingMenuSpaceFrame: CGRect?
    var cgStatusItems: [CGRect] = [], trusted = true
    var cgStatusItemOverlap: Bool { !cgStatusItems.isEmpty }
    var session = NotchSessionState(), observers: [(NotificationCenter, Int)] = []
    var actions: [Notification.Name: () -> Void] = [:]
    var power = PowerReading(), powerSampler: Sampler? = Sampler()
    var showsSystemFeedback = true, presented: [NotchNotice] = []
    var nextMascotVisitWork: DispatchWorkItem?, mascotVisitWork: DispatchWorkItem?, mascotVisit: NotchMascotVisit?
    enum Idle { case none, battery }
    var mascotRestsInView = false, mascotTucked = false, idleContent = Idle.none

    func compactStripSize(for activity: Activity, companion: Activity? = nil) -> CGSize {
        companion == nil ? CGSize(width: 300, height: 20) : CGSize(width: 200, height: 38)
    }
    func capsuleNoticeSize(_ notice: NotchNotice) -> CGSize { CGSize(width: 220, height: 30) }
    func capsuleStripSize(for activity: Activity, companion: Activity?) -> CGSize { compactStripSize(for: activity, companion: companion) }
    func scheduleNoticeDismissal(after delay: Double) { noticeWork = DispatchWorkItem {} }
    func mutatePresentation(transitionContent: NotchContentTransition, _ change: () -> Void) { change() }
    func provideHapticFeedback() { log.append("haptic") }
    func requestScratchpadFind(_ action: NSTextFinder.Action) { finds.append(action) }
    func collapse() { log.append("collapse") }
    func goBack() { log.append("back") }
    func collapseCaptureControls() { captureControlsCollapsed = true }
    func cancelCaptureControls() { log.append("cancel") }
    func endDeparture() { log.append("end") }
    func removeHoverExitMonitors() { log.append("exit") }
    func removeHiddenHoverMonitors() { hiddenHoverMonitors = [] }
    func removeScreenEdgeClickMonitors() { screenEdgeClickMonitors = [] }
    func handleScreenEdgeEvent(_ event: NSEvent) { log.append("edge") }
    func hover(_ entered: Bool) { log.append(entered ? "enter" : "leave") }
    func open() { log.append("open") }
    func openCountdownEvent() { log.append("countdown") }
    func move(to screen: NSScreen) { log.append("move") }
    func AXIsProcessTrusted() -> Bool { trusted }
    func updateStatusItemOverlap() { log.append("overlap") }
    func syncRestingMousePolicy() { log.append("mouse") }
    func syncMirrors() { log.append("mirrors") }
    func readHostedStatusItems() { log.append("read") }
    func clearStatusItemOverlap() { log.append("clear") }
    func stopStatusItemOverlapMonitoring() { log.append("stop") }
    func resetStatusItemOverlap() { statusItemOverlapHold = nil }
    func CGSessionCopyCurrentDictionary() -> Any? { ["CGSSessionScreenIsLocked": true] }
    func observe(_ center: NotificationCenter, _ name: Notification.Name, action: @escaping () -> Void) { actions[name] = action }
    func updateSession(_ change: (inout NotchSessionState) -> Void) { change(&session) }
    func refreshPresentation() { log.append("refresh") }
    func screenParametersDidChange() {}
    func schedulePreferenceSync() { log.append("sync") }
    func syncPanelKey() {}
    func fullscreenEnvironmentDidChange() { log.append("space") }
    func applyMenuSpace(_ value: Int?) { log.append("apply") }
    func invalidateMenuSpace() { log.append("invalidate") }
    func applicationDidActivate() {}
    @discardableResult func show(_ banner: NotchNotice) -> Bool {
        guard showsSystemFeedback else { return false }
        notice = banner
        presented.append(banner)
        log.append("show")
        return true
    }
    func reactMascot(_ reaction: NotchMascotReaction) { log.append(reaction.rawValue) }
    func CACurrentMediaTime() -> Double { DispatchQueue.main.now }
    func canHostMascotVisit() -> Bool { !expanded }
    func beginMascotCameo(_ reaction: NotchMascotReaction) { log.append("cameo") }
    func scheduleMascotVisit(after delay: Double) { log.append("retry") }
    func setMascotVisit(_ visit: NotchMascotVisit) { mascotVisit = visit }
    func endMascotVisit() { mascotVisit = nil }
}
