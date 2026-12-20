// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI

let suite = TestSuite()
let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
enum NotchLyricsSupport {
    // Insert LyricsSupport
}
enum NotchMenuBarLayout {
    // Insert Support
}

final class UserDefaults {
    static let standard = UserDefaults()
    var enabled = true, data: Data?
    func bool(forKey key: String) -> Bool { enabled }
    func data(forKey key: String) -> Data? { data }
}
enum DefaultsKey {
    static let notchDownloadsEnabled = "downloads", notchDownloadsFolderBookmark = "folder"
    static let notchNotificationsEnabled = "notifications", notchDismissNativeNotifications = "dismiss"
}
enum AppFeature {
    case mixer, brightness, keepAwake, micMute, screenshot, screenRecorder, commandBar, scratchpad
    case monitorNetwork, notchTimer, notchCalendar, notchDownloads, notchNotifications
    static var disabled: Set<Self> = []
    var isAvailable: Bool { !Self.disabled.contains(self) }
    func isAvailable(in defaults: UserDefaults) -> Bool { defaults.enabled && isAvailable }
}
enum NotchModule: String {
    case mixer, music, timer, calendar, system, downloads, notifications
    var symbol: String { rawValue }
}
enum NotchSupport {
    static var pages: [NotchModule] = [.system, .music]
    static func modules(in defaults: UserDefaults = .standard) -> [NotchModule] { pages }
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool { true }
}

func controls() {
    var probes = 0
    NotchControlItem.keyboardLightIsSupported = { probes += 1; return false }
    AppFeature.disabled = [.brightness, .monitorNetwork]
    suite.expect(!NotchControlItem.keyboardLight.isAvailable() && probes == 0, "no probe for a disabled feature")
    suite.expect(!NotchControlItem.speedTest.isAvailable() && NotchControlItem.music.isAvailable(),
                 "the system page alone does not enable a speed test")
    AppFeature.disabled = []
    suite.expect(NotchControlItem.volume.isAvailable() && !NotchControlItem.mixer.isAvailable(),
                 "the volume level survives a hidden mixer")
    suite.expect(!NotchControlItem.keyboardLight.isAvailable() && probes == 1, "enabled brightness requires a hardware probe")
    let other = UserDefaults()
    other.enabled = false
    suite.expect(!NotchControlItem.volume.isAvailable(in: other) && NotchControlItem.panel.isAvailable(in: other),
                 "feature checks respect the caller's preferences")
}

final class Folder {
    struct URL {
        typealias BookmarkResolutionOptions = Foundation.URL.BookmarkResolutionOptions
        init?(resolvingBookmarkData data: Data, options: BookmarkResolutionOptions,
              relativeTo: URL?, bookmarkDataIsStale stale: inout Bool) throws {
            suite.expect(options == [.withSecurityScope, .withoutUI, .withoutMounting], "silent scoped lookup")
            guard data.first != 0 else { throw CocoaError(.fileReadCorruptFile) }
            stale = data.first == 1
        }
    }
    var folder: URL?, folderName: String? = "old", folderUnavailable = true, stops = 0, starts = 0
    func start(_ url: URL) { folder = url; starts += 1 }
    func stop() { stops += 1; folder = nil }
    // Insert DownloadService

    func check() {
        NotchSupport.pages = [.downloads]
        syncWithPreferences()
        suite.expect(folderName == nil && !folderUnavailable, "absent bookmark clears a previous error")
        for byte: UInt8 in [0, 1, 2] {
            UserDefaults.standard.data = Data([byte])
            folderUnavailable = false
            syncWithPreferences()
            suite.expect(folderUnavailable == (byte != 2) && (folder != nil) == (byte == 2), "bookmark state \(byte)")
        }
        syncWithPreferences()
        NotchSupport.pages = []
        syncWithPreferences()
        suite.expect(starts == 1 && stops == 1, "reuse a running watch until the page is removed")
    }
}

enum NotchNotificationSources {
    typealias Identity = (name: String, bundleIdentifier: String)
    static let lock = NSLock()
    static var installed: [Identity] = [("Alias", "a"), ("Mail", "b"), ("Mail", "c")]
    struct NSWorkspace {
        static let shared = NSWorkspace()
        let runningApplications: [(localizedName: String?, bundleIdentifier: String?)] = [(nil, "a"), ("Chat", "a")]
    }
    static var reads = 0
    static func refreshIfStale() { reads += 1 }
    // Insert NotificationReader
}
typealias Flow = NotchMusicAutomationFlowContract
final class Scanner {
    typealias DispatchQueue = Flow.DispatchQueue
    final class Reader {
        struct Snapshot { let items: [NotchSystemNotification] = [] }
        var snapshot: Snapshot? = Snapshot()
        func read() -> Snapshot? {
            suite.expect(NotchNotificationSources.reads > 0, "refresh before reading")
            return snapshot
        }
    }
    let queue = Flow.Scheduler()
    var reader: Reader? = Reader()
    var generation = UUID(), reading = false, monitoring = true, rescan = true
    var events = [String]()
    func accept(_ items: [NotchSystemNotification]) { events.append("accept") }
    func placeNative() { events.append("place") }
    func scheduleScan() { events.append("schedule") }
    // Insert NotificationService

    func check() {
        suite.expect(NotchNotificationSources.source(for: ["Alias"])?.name == "Chat"
                     && NotchNotificationSources.source(for: ["Mail"]) == nil, "running alias wins, ambiguous names stay unresolved")
        scan(); scan()
        queue.drain()
        suite.expect(reading && events.isEmpty && NotchNotificationSources.reads == 1, "coalesce until main completion")
        DispatchQueue.main.drain()
        suite.expect(!reading && !rescan && events == ["accept", "place", "schedule"], "publish then place then schedule")
        events = []
        reader?.snapshot = nil
        scan(); queue.drain(); DispatchQueue.main.drain()
        suite.expect(events == ["place"] && !reading, "failed snapshots still trigger placement")
        scan(); queue.drain()
        generation = UUID()
        DispatchQueue.main.drain()
        suite.expect(reading && events == ["place"], "an expired reply cannot clear a new generation")
    }
}

extension NotchMusicAutomationFlowContract.NotchMusicAutomation {
    // Insert MusicAutomation
}
extension NotchMusicAutomationFlowContract {
    final class Player {
        typealias Command = NotchPlaybackCommand
        let queue = Scheduler()
        var playback: NotchPlayback?, automationCancellation = DispatchWorkItem {}, automationTimeout: DispatchWorkItem?
        var commandPending = true, commandFailed = false, awaitingAutomationValidation = true
        var requestingAccess = false, open = true, refreshes = 0
        private var automationAction: AutomationAction?
        func refreshAutomation() { refreshes += 1 }
        func refresh(for playback: NotchPlayback?) { refreshes += 1 }
        // Insert MusicService
        // Insert ShuffleService

        func check() {
            let target = NotchMusicAutomation.Target(pid: 42)
            let player = NotchMusicAutomation.Availability(target: target, capabilities: .init(), access: .consent)
            requestAccess(player)
            NotchMusicAutomation.alive = false
            DispatchQueue.worker.drain()
            suite.expect(requestingAccess && AppleScriptRunner.prompts.isEmpty, "exit before prompting")
            DispatchQueue.main.drain()
            suite.expect(!requestingAccess && refreshes == 1 && NotchMusicService.shared.refreshes == 1,
                         "recheck both playback and shuffle after consent")
            NotchMusicAutomation.alive = true
            requestAccess(player)
            DispatchQueue.worker.drain()
            open = false
            DispatchQueue.main.drain()
            suite.expect(!requestingAccess && AppleScriptRunner.prompts.count == 1 && refreshes == 1, "closed page skips refresh")
            let track = RadialNowPlayingSnapshot(title: "Tune", artist: nil, album: nil, artworkData: nil,
                                                 appBundleIdentifier: nil, appPID: 42)
            let song = NotchPlayback(track: track, isPlaying: true, elapsed: 0, duration: 120, rate: 1, sampledAt: Date(),
                                     canSeek: false, commandContext: .init(pid: 42, revision: UUID()))
            playback = song
            let action = AutomationAction(command: .next, playback: song, availability: player)
            automationAction = action
            let timeout = DispatchWorkItem {}
            automationTimeout = timeout
            receiveValidation(["validationRequest": "old", "validationOK": true])
            suite.expect(awaitingAutomationValidation && !timeout.isCancelled, "ignore mismatched request")
            NotchMusicAutomation.permission = .denied
            for _ in 0..<2 { receiveValidation(["validationRequest": action.id.uuidString, "validationOK": true]) }
            suite.expect(timeout.isCancelled && queue.jobs.count == 1, "validation cancels timeout and queues exactly once")
            queue.drain(); DispatchQueue.main.drain()
            suite.expect(!commandPending && commandFailed && refreshes == 2, "revocation recovers without replaying the action")
            automationAction = action
            automationCancellation = DispatchWorkItem {}
            awaitingAutomationValidation = true
            commandPending = true
            receiveValidation(["validationRequest": action.id.uuidString, "validationOK": true])
            queue.drain()
            automationAction = AutomationAction(command: .previous, playback: song, availability: player)
            DispatchQueue.main.drain()
            suite.expect(commandPending && refreshes == 2, "a late failure cannot consume a replacement command")
        }
    }
}

func dictionaries() throws {
    let xml = #"<dictionary><suite name="Test" code="TEST"><command name="playpause" code="ABCDplay"/></suite></dictionary>"#
    typealias Capabilities = NotchMusicAutomationCapabilities
    func load(_ name: String, bytes: Int, external: Bool = false) throws -> Bool {
        let bundle = scratch.appendingPathComponent(UUID().uuidString + ".bundle")
        let contents = bundle.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["OSAScriptingDefinition": name, "CFBundleIdentifier": "test." + UUID().uuidString]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let file = resources.appendingPathComponent("Test.sdef")
        let target = external ? scratch.appendingPathComponent("outside.sdef") : file
        try Data(xml.padding(toLength: bytes, withPad: " ", startingAt: 0).utf8).write(to: target)
        if external { try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target) }
        return Capabilities.load(bundleURL: bundle)?.canToggle == true
    }
    suite.expect(try load("Test", bytes: Capabilities.maximumBytes), "accept a dictionary at the exact byte limit")
    suite.expect(try load("Test.sdef", bytes: xml.count), "accept the explicit suffix")
    suite.expect(try !load("Test", bytes: Capabilities.maximumBytes + 1), "reject a valid prefix with excess bytes")
    suite.expect(try !load("Test", bytes: xml.count, external: true), "reject a resource symlink escaping the bundle")
    suite.expect(try !load("../Test", bytes: xml.count), "reject relative resource paths")
}

final class Covers {
    enum NotchBrowserArtworkSupport {
        typealias SessionTab = UInt8
        static let maximumSessionFileBytes = 2
        static var reads = 0
        static func decodeMozLZ4(_ data: Data) -> Data? { reads += 1; return data.isEmpty ? nil : data }
        static func openTabs(inSession data: Data) -> [UInt8] { Array(data) }
        static func youTubeTabs(_ tabs: [UInt8]) -> [UInt8] { tabs.filter { $0 > 0 } }
    }
    var file = (url: scratch.appendingPathComponent("fixture"), modified: Date(), size: 0)
    var session: (file: URL, modified: Date, size: Int, tabs: [UInt8]?)?
    func latestSessionFile(bundle: String) -> (url: URL, modified: Date, size: Int)? { file }
    typealias Lookup = Int
    var valid = true, cancelled = false, requests = [URL]()
    var response: ((Data?) -> Void)?
    func accepts(_ lookup: Int) -> Bool { valid }
    func finish(_ lookup: Int, failed: Bool) { cancelled = !failed }
    static func squareCover(_ data: Data) -> Data? { data.isEmpty ? nil : data }
    func load(_ url: URL, accept: String, for lookup: Int, completion: @escaping (Data?) -> Void) {
        requests.append(url)
        response = completion
    }
    // Insert BrowserArtwork

    func check() throws {
        try Data().write(to: file.url)
        suite.expect(youTubeTabs(bundle: "") == nil && youTubeTabs(bundle: "") == nil
                     && NotchBrowserArtworkSupport.reads == 1, "cache an unreadable session")
        try Data([0, 2]).write(to: file.url)
        file.size = 2
        suite.expect(youTubeTabs(bundle: "")?.tabs == [2], "changing size invalidates the negative cache")
        try Data([0, 0]).write(to: file.url)
        suite.expect(youTubeTabs(bundle: "")?.tabs == [2], "the cache uses metadata until a write is reported")
        file.modified.addTimeInterval(1)
        suite.expect(youTubeTabs(bundle: "")?.tabs == [], "a valid session without matches differs from a failed read")
        file.size = 3
        suite.expect(youTubeTabs(bundle: "") == nil && NotchBrowserArtworkSupport.reads == 3, "skip oversized sessions")
        let urls = ["a", "b", "c"].map { scratch.appendingPathComponent($0) }
        var replies = [Data?]()
        download([], for: 1) { replies.append($0) }
        suite.expect(replies == [nil] && requests.isEmpty, "an empty cover list completes with no image")
        replies.removeAll()
        download(urls, for: 1) { replies.append($0) }
        response?(nil); response?(Data()); response?(Data([1]))
        suite.expect(requests == urls && replies == [Data([1])], "skip missing and undecodable covers in order")
        download(urls, for: 2) { replies.append($0) }
        valid = false
        response?(nil)
        response = nil
        suite.expect(cancelled && requests.count == 4 && replies.count == 1, "cancellation suppresses retries and completion")
    }
}

final class Host {
    var relocationHidden = true, relocationGeneration = 1, hidesWhenSettled = false, restoresKeyAfterRelocation = true
    var panel: Host { self }
    var contentView: Host? { self }
    var holdsWave = true, isVisible = true
    var layout: (() -> Void)?, front: (() -> Void)?
    var events = [String]()
    enum CATransaction { static func flush() {} }
    func layoutSubtreeIfNeeded() { events.append("layout"); layout?() }
    func orderFrontRegardless() { events.append("front"); front?() }
    func makeKey() { events.append("key") }
    func releaseEqualizerPose() { events.append("release") }
    func cancelRelocation() { events.append("cancel") }
    static var windows = [[String: Any]]()
    static func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ id: CGWindowID) -> Any? { windows }
    // Insert WindowHost

    static func check() {
        let host = Host()
        host.layout = { host.hidesWhenSettled = true }
        host.orderFrontForRelocation()
        suite.expect(host.events == ["layout", "cancel"], "layout can abandon the reveal")
        host.layout = nil
        host.hidesWhenSettled = false
        host.events = []
        host.front = { host.relocationGeneration += 1 }
        host.orderFrontForRelocation()
        suite.expect(host.events == ["layout", "front"] && host.holdsWave, "leave key and pose to a newer relocation")
        host.front = nil
        let fresh = Host()
        fresh.orderFrontForRelocation()
        suite.expect(fresh.events == ["layout", "front", "key", "release"] && !fresh.holdsWave, "restore after layout")
        func shows(_ owner: String, _ layer: Int, _ width: CGFloat) -> Bool {
            windows = [[kCGWindowOwnerName as String: owner, kCGWindowLayer as String: layer,
                        kCGWindowBounds as String: ["Width": width, "Height": CGFloat(99)]]]
            return overviewIsVisible(on: CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        suite.expect(shows("Dock", 18, 5) && !shows("WindowManager", 18, 200)
                     && shows("WindowManager", 19, 199) && !shows("WindowManager", 19, 198.9),
                     "only WindowManager requires a display-sized layer 19 window")
    }
}

@MainActor struct Strip {
    struct AgentProvider: Hashable { let tint: Color }
    struct AgentPeriodUsage {
        var fullyPriced = false, byProvider = [AgentProvider: Int]()
    }
    let providers = [AgentProvider]()
    // Insert AgentsView

    enum Content { case agents, music, battery, none }
    struct Power { var chargePercent: Int? }
    var service = (idleContent: Content.none, power: Power())
    var music = (artwork: Int?.none, playback: NotchPlayback?.none, artworkTint: Tint?.none)
    struct Tint { let color: Color }
    let size = CGSize.zero, geometry = 0, lowBatteryTint = false, lowBatteryThreshold = 20
    let earlyBatteryWarning = true, earlyBatteryThreshold = 30
    enum CapsuleLayout {
        static let symbolSize: CGFloat = 10
        static var smallFont: CTFont { CTFontCreateWithName("Helvetica" as CFString, 10, nil) }
        static func artworkSide(_ geometry: Int) -> CGFloat { 16 }
    }
    enum NotchRestingBattery {
        static func symbol(for power: Power) -> String { "battery.100" }
        static func tint(for power: Power, tint: Bool, threshold: Int, early: Bool, earlyThreshold: Int) -> Color { .red }
    }
    final class Log { var events = [String]() }
    let log = Log()
    func NotchCapsuleRow<V: View>(size: CGSize, geometry: Int, @ViewBuilder content: () -> V) -> V { content() }
    func NotchAgentRestingWing(leading: Bool) -> EmptyView { log.events.append(leading ? "left" : "right"); return EmptyView() }
    func NotchMusicCover(artwork: Int, side: CGFloat, radius: CGFloat) -> EmptyView {
        suite.expect(side == 16 && radius == 8, "round cover")
        log.events.append("cover")
        return EmptyView()
    }
    func NotchLiveEqualizerBars(bars: Int, barWidth: CGFloat, height: CGFloat, tint: Color) -> EmptyView {
        suite.expect(bars == 3 && barWidth == 2 && height == 10 && tint == .white, "playing indicator")
        log.events.append("bars")
        return EmptyView()
    }
    // Insert CapsuleViews

    mutating func check() {
        let plan = UsageSplit(weights: [0, 1, 3])
        suite.expect(plan.visible == [1, 2] && plan.width(at: 1, in: 50) == 14 && plan.width(at: 2, in: 50) == 34,
                     "only nonempty segments share the extra width")
        suite.expect(plan.width(at: 2, in: 2) == 4 && UsageSplit(weights: []).total == 0, "minimum width and empty state")
        service.idleContent = .agents
        _ = resting
        service.idleContent = .music
        music.artwork = 1
        _ = resting
        let track = RadialNowPlayingSnapshot(title: nil, artist: nil, album: nil, artworkData: nil, appBundleIdentifier: nil, appPID: nil)
        music.playback = NotchPlayback(track: track, isPlaying: true, elapsed: 0, duration: 100,
                                       rate: 1, sampledAt: Date(), canSeek: false)
        music.artwork = nil
        _ = resting
        suite.expect(log.events == ["left", "right", "cover", "bars"], "wings and independent cover and playback states")
    }
}
extension Int { func weight(byCost: Bool) -> Double { Double(self) } }
extension View { func capsuleCentred(_ symbol: String, weight: NSFont.Weight) -> Self { self } }

NotchNotificationReaderTests.run(suite)
OrbitNoticesRegressionTests.run(suite)
controls()
Folder().check()
let scanner = Scanner(), player = Flow.Player()
scanner.check()
player.check()
try dictionaries()
try Covers().check()
Host.check()
MainActor.assumeIsolated {
    var strip = Strip()
    strip.check()
}
suite.finish()
