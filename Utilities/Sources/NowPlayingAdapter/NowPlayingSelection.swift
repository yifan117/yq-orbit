// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate client discovery, source ranking and command validation.

import AppKit
import Foundation
import ObjectiveC

/// The watched surface owns its destination independently of the system's
/// latest player. Reads and commands use this same path, without changing the
/// system-wide player or requesting automation permission.
enum NotchNativePlayback {
    struct Target {
        let pid: Int32
        let bundleIdentifier: String
        let path: NSObject
        var itemIdentifier: String?
        var allowsDirectCommands = false
        var requiresCurrentPlayer = false
        var playPauseCommand: Int32 = 2
        var applicationBundleIdentifier: String?

        var isRunning: Bool {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
            return NotchNativePlayback.resolvedBundleIdentifier(for: app) == bundleIdentifier
        }
    }

    private static let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
    private static let callbacks = DispatchQueue(label: "com.yqsoftware.utilities.now-playing-selection-callbacks")
    private static let lock = NSLock()
    private static var selected: Target?
    private static var identity: Identity?
    private static var context: NotchPlaybackContext?
    private static var sources: [NotchPlaybackSource] = []
    private static var selection: NotchPlaybackSource.Selection?
    /// System uptime at which the chosen source, still without a track, is
    /// released. A monotonic clock, so changing the time cannot stretch it.
    private static var releaseAt: TimeInterval?
    /// Set before the watch starts; the one-shot reader does not use selection.
    static var includeOtherPlayers = false

    static var sourceReply: [String: Any] {
        let (choices, manual) = lock.withLock { (sources, selection) }
        var fields: [String: Any] = ["sourceIsAutomatic": manual == nil, "sources": choices.map(\.reply)]
        fields["selectedPID"] = manual?.pid
        return fields
    }

    static var pendingRelease: TimeInterval? {
        lock.withLock {
            guard let deadline = releaseAt, selection != nil else { return nil }
            return deadline > ProcessInfo.processInfo.systemUptime ? deadline : nil
        }
    }

    static func choose(_ requested: NotchPlaybackSource.Selection?) {
        lock.withLock {
            if let requested, !sources.contains(where: { $0.hasTrack && $0.selection == requested }) { return }
            (selection, releaseAt) = (requested, nil)
        }
    }

    private struct Identity: Equatable {
        let item: String?
        let metadata: [String]

        init?(_ info: [String: Any]) {
            func field(_ suffix: String) -> String {
                info["kMRMediaRemoteNowPlayingInfo" + suffix] as? String ?? ""
            }
            let name = field("Title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let candidate = info["itemIdentifier"] as? String ?? field("ContentItemIdentifier")
            if NotchPlaybackCommand.validIdentifier(candidate) {
                item = candidate
                metadata = []
            } else {
                item = nil
                let seconds = info["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber
                let rounded = seconds.flatMap { $0.doubleValue.isFinite ? String($0.doubleValue.rounded()) : nil }
                metadata = [name, field("Artist"), field("Album"), rounded ?? ""]
            }
        }
    }

    static var target: Target? {
        lock.withLock { selected }
    }

    private static func playPauseCommand(for info: [String: Any]) -> Int32 {
        let playing: Bool
        if let explicit = info["isPlaying"] as? Bool {
            playing = explicit
        } else {
            guard let value = info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber,
                  value.doubleValue.isFinite, value.doubleValue >= 0 else { return 2 }
            playing = value.doubleValue > 0
        }
        guard info[playing ? "canPause" : "canPlay"] as? Bool == true else { return 2 }
        return playing ? 1 : 0
    }

    static func select() -> Target? {

        typealias ReadClient = @convention(c) (DispatchQueue, @escaping @convention(block) (AnyObject?) -> Void) -> Void
        typealias ReadClients = @convention(c) (DispatchQueue, @escaping @convention(block) (NSArray?) -> Void) -> Void
        typealias PID = @convention(c) (AnyObject) -> Int32
        typealias ClientString = @convention(c) (AnyObject) -> Unmanaged<CFString>?
        typealias Presentation = (name: String?, application: String?)
        struct Directory {
            var current: Int32?
            var registered = [Int32]()
            var labels = [Int32: Presentation]()
        }

        let limit = 16
        func discover() -> Directory? {
            guard let single = function(handle, "MRMediaRemoteGetNowPlayingClient", as: ReadClient.self),
                  let pid = function(handle, "MRNowPlayingClientGetProcessIdentifier", as: PID.self) else { return nil }
            let guardResults = NSLock()
            var directory = Directory()
            let primary = DispatchSemaphore(value: 0)
            single(callbacks) { client in
                guardResults.withLock { directory.current = client.map(pid) }
                primary.signal()
            }
            // Optional enumeration can time out independently of the current player.
            let extra = DispatchGroup()
            if let enumerate = function(handle, "MRMediaRemoteGetNowPlayingClients", as: ReadClients.self) {
                let name = function(handle, "MRNowPlayingClientGetDisplayName", as: ClientString.self)
                let parent = function(handle, "MRNowPlayingClientGetParentAppBundleIdentifier", as: ClientString.self)
                extra.enter()
                enumerate(callbacks) { clients in
                    guardResults.withLock {
                        for client in (clients as? [AnyObject] ?? []).prefix(limit) {
                            let id = pid(client)
                            directory.registered.append(id)
                            directory.labels[id] = (name?(client)?.takeUnretainedValue() as String?,
                                                    parent?(client)?.takeUnretainedValue() as String?)
                        }
                    }
                    extra.leave()
                }
            }
            guard primary.wait(timeout: .now() + 0.5) == .success else { return nil }
            _ = extra.wait(timeout: .now() + 0.2)
            return guardResults.withLock { directory }
        }

        guard let directory = discover() else {
            // A failed scan gives no information about the lifetime of a manual choice.
            lock.withLock { sources.removeAll() }
            return nil
        }
        let priority = lock.withLock { [selection?.pid, directory.current, selected?.pid].compactMap { $0 } }
        let music = NSWorkspace.shared.runningApplications.compactMap { isMusicApp($0) ? $0.processIdentifier : nil }
        var seen = Set<Int32>()
        var apps = [NSRunningApplication]()
        for pid in priority + music + directory.registered where pid > 0 && !seen.contains(pid) {
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            seen.insert(pid)
            apps.append(app)
            if apps.count == limit { break }
        }

        // State and metadata can arrive in either order. Keep a route per PID,
        // then resolve each completed metadata read against the final state map.
        let readings = NSLock()
        let metadata = DispatchGroup()
        let playback = DispatchGroup()
        var routes = [Int32: Target]()
        var states = [Int32: Bool]()
        var completed = [NotchPlaybackSource]()
        for app in apps {
            guard var route = makeTarget(app) else { continue }
            let pid = route.pid
            let label = directory.labels[pid]
            if let parent = label?.application, NotchPlaybackCommand.validIdentifier(parent) {
                route.applicationBundleIdentifier = parent
            }
            routes[pid] = route
            playback.enter()
            readPlaybackState(route, queue: callbacks) { state in
                readings.withLock { states[pid] = state }
                playback.leave()
            }
            metadata.enter()
            readInfo(route, artwork: false, queue: callbacks) { [route] info in
                let rate = info?["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber
                let name = info?["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? ""
                let entry = NotchPlaybackSource(
                    pid: pid, bundleIdentifier: route.bundleIdentifier,
                    isMusicApp: isMusicApp(app, parentBundleIdentifier: route.applicationBundleIdentifier),
                    isPlaying: (rate?.doubleValue ?? 0) > 0,
                    hasTrack: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    displayName: label?.name ?? app.localizedName)
                readings.withLock { completed.append(entry) }
                metadata.leave()
            }
        }
        _ = metadata.wait(timeout: .now() + 1)
        _ = playback.wait(timeout: .now() + 0.2)
        let (answers, flags) = readings.withLock { (completed, states) }
        let ready = answers.map { entry -> NotchPlaybackSource in
            guard let flag = flags[entry.pid] else { return entry }
            return .init(pid: entry.pid, bundleIdentifier: entry.bundleIdentifier,
                         isMusicApp: entry.isMusicApp, isPlaying: flag, hasTrack: entry.hasTrack,
                         displayName: entry.displayName)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let choice = lock.withLock { () -> (manual: NotchPlaybackSource.Selection?, waiting: Bool) in
            if let manual = selection {
                let app = NSRunningApplication(processIdentifier: manual.pid)
                let live = app?.isTerminated == false && app.flatMap { resolvedBundleIdentifier(for: $0) } == manual.bundleIdentifier
                // Silence leaves the deadline alone. Only an explicit empty
                // track starts the five-second window between browser videos.
                if let row = ready.first(where: { $0.selection == manual }) {
                    releaseAt = row.hasTrack ? nil : (releaseAt ?? now + 5)
                }
                if !live || releaseAt.map({ now >= $0 }) == true {
                    (selection, releaseAt) = (nil, nil)
                }
            }
            let waiting = selection != nil && releaseAt != nil
            sources = ready.filter { $0.hasTrack || (waiting && $0.selection == selection) }
                .sorted { $0.pid < $1.pid }
            return (selection, waiting)
        }
        if let manual = choice.manual, !choice.waiting,
           !ready.contains(where: { $0.hasTrack && $0.selection == manual }) { return nil }

        guard let winner = NotchPlaybackSource.preferred(in: ready, previousPID: target?.pid,
            systemPID: directory.current, selection: choice.manual, includeOtherPlayers: includeOtherPlayers),
              var result = routes[winner.pid] else { return nil }
        typealias Check = @convention(c) (AnyObject, Selector) -> Bool
        let builtIn = ["isSystemMediaApplication", "isSystemPodcastsApplication", "isSystemBooksApplication"]
            .map(NSSelectorFromString).contains { selector in
                guard result.path.responds(to: selector) else { return false }
                let check = unsafeBitCast(result.path.method(for: selector), to: Check.self)
                return check(result.path, selector)
            }
        result.requiresCurrentPlayer = !builtIn && result.pid == directory.current
        result.allowsDirectCommands = builtIn
            ? stringConstant("kMRMediaRemoteOptionNowPlayingContentItemID") != nil
            : result.requiresCurrentPlayer
        return result
    }

    @discardableResult
    static func publish(_ target: Target?, info: [String: Any] = [:]) -> NotchPlaybackContext? {
        let recording = Identity(info)
        return lock.withLock {
            guard var route = target, let recording else {
                (selected, identity, context) = (target, nil, nil)
                return nil
            }
            let samePlayer = selected?.pid == route.pid && selected?.bundleIdentifier == route.bundleIdentifier
            if !samePlayer || identity != recording {
                context = NotchPlaybackContext(pid: route.pid, revision: UUID())
            }
            route.itemIdentifier = recording.item
            route.playPauseCommand = playPauseCommand(for: info)
            (selected, identity) = (route, recording)
            return context
        }
    }

    static func updatePlayPauseCommand(for target: Target, info: [String: Any]) {
        guard let recording = Identity(info) else { return }
        lock.withLock {
            guard identity == recording, selected?.path === target.path,
                  selected?.pid == target.pid, selected?.bundleIdentifier == target.bundleIdentifier else { return }
            selected?.playPauseCommand = playPauseCommand(for: info)
        }
    }

    static func validatedTarget(for requested: NotchPlaybackContext) -> Target? {
        let (published, route, recording) = lock.withLock { (context, selected, identity) }
        guard requested == published, let route, route.isRunning, let recording else { return nil }
        // The callback never touches shared playback state. A late answer
        // signals only this request, even after the one-second deadline.
        let done = DispatchSemaphore(value: 0)
        var confirmed = false
        readInfo(route, artwork: false, queue: callbacks) { raw in
            confirmed = (raw as? [String: Any]).flatMap(Identity.init) == recording
            done.signal()
        }
        guard done.wait(timeout: .now() + 1) == .success, confirmed else { return nil }
        return lock.withLock {
            guard requested == context, recording == identity, selected?.path === route.path,
                  selected?.isRunning == true else { return nil }
            return selected
        }
    }

    static func readInfo(_ target: Target, artwork: Bool, queue: DispatchQueue,
                         completion: @escaping (NSDictionary?) -> Void) {
        typealias Read = @convention(c) (AnyObject, Bool, DispatchQueue,
            @escaping @convention(block) (NSDictionary?, UnsafeRawPointer?) -> Void) -> Void
        typealias CopyArtwork = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFData>?
        guard target.isRunning,
              let read = function(handle, "MRMediaRemoteGetNowPlayingInfoForPlayer", as: Read.self) else {
            completion(nil); return
        }
        read(target.path, artwork, queue) { info, cover in
            let fields = info?.mutableCopy() as? NSMutableDictionary
            defer { completion(fields) }
            guard let fields, let cover,
                  let load = function(handle, "MRNowPlayingArtworkCopyImageData", as: CopyArtwork.self),
                  let bytes = load(cover)?.takeRetainedValue() else { return }
            fields["kMRMediaRemoteNowPlayingInfoArtworkData"] = bytes as Data
        }
    }

    static func supportedCommands(_ target: Target, queue: DispatchQueue, completion: @escaping (NSArray?) -> Void) {
        typealias Read = @convention(c) (AnyObject, DispatchQueue, @escaping @convention(block) (NSArray?) -> Void) -> Void
        guard let read = function(handle, "MRMediaRemoteGetSupportedCommandsForPlayer", as: Read.self) else {
            completion(nil); return
        }
        read(target.path, queue, completion)
    }

    /// Whether the player says it is playing, as the system's Now Playing
    /// shows it. Nil when the state is unknown or cannot be read.
    static func readPlaybackState(_ target: Target, queue: DispatchQueue, completion: @escaping (Bool?) -> Void) {
        typealias Read = @convention(c) (AnyObject, DispatchQueue, @escaping @convention(block) (UInt32) -> Void) -> Void
        guard target.isRunning,
              let read = function(handle, "MRMediaRemoteGetPlaybackStateForPlayer", as: Read.self) else {
            completion(nil); return
        }
        read(target.path, queue) { state in
            // 1 playing; 2 paused, 3 stopped, 4 interrupted. Unknown (0)
            // and seeking (5) leave the rate to decide.
            switch state {
            case 1: completion(true)
            case 2, 3, 4: completion(false)
            default: completion(nil)
            }
        }
    }

    private static func currentPlayerPID() -> Int32? {
        typealias Read = @convention(c) (DispatchQueue, @escaping @convention(block) (AnyObject?) -> Void) -> Void
        typealias PID = @convention(c) (AnyObject) -> Int32
        guard let read = function(handle, "MRMediaRemoteGetNowPlayingClient", as: Read.self),
              let getPID = function(handle, "MRNowPlayingClientGetProcessIdentifier", as: PID.self) else { return nil }
        let done = DispatchSemaphore(value: 0)
        var owner: Int32?
        read(callbacks) { client in
            owner = client.map(getPID)
            done.signal()
        }
        return done.wait(timeout: .now() + 0.5) == .success ? owner : nil
    }

    @discardableResult
    static func send(_ command: Int32, options: CFDictionary? = nil, to target: Target) -> Bool {
        typealias Send = @convention(c) (Int32, CFDictionary?, AnyObject, UInt32, DispatchQueue,
            @escaping @convention(block) (UInt32, NSArray?) -> Void) -> Bool
        guard target.isRunning && target.allowsDirectCommands else { return false }
        if target.requiresCurrentPlayer && currentPlayerPID() != target.pid { return false }
        guard let deliver = function(handle, "MRMediaRemoteSendCommandToPlayer", as: Send.self) else { return false }
        var fields = options as? [String: Any] ?? [:]
        if let item = target.itemIdentifier, let key = stringConstant("kMRMediaRemoteOptionNowPlayingContentItemID") {
            fields[key] = item
        } else if !target.requiresCurrentPlayer {
            return false
        }

        let done = DispatchSemaphore(value: 0)
        var accepted = false
        let payload = fields.isEmpty ? nil : fields as CFDictionary
        let queued = deliver(command, payload, target.path, 0, callbacks) { error, results in
            defer { done.signal() }
            guard error == 0, let statuses = results as? [NSNumber] else { return }
            accepted = statuses.contains { $0.intValue == 0 }
        }
        return queued && done.wait(timeout: .now() + 2) == .success && accepted
    }

    static func stringConstant(_ name: String) -> String? {
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        return symbol.assumingMemoryBound(to: NSString?.self).pointee as String?
    }

    /// A Now Playing client can have a registered app bundle even when its
    /// running process has no Launch Services bundle identifier. Resolve the
    /// bundle identity for any such player, and reuse it for later checks.
    private static func resolvedBundleIdentifier(for app: NSRunningApplication) -> String? {
        let identifier = app.bundleIdentifier
            ?? app.bundleURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
        return identifier.flatMap { NotchPlaybackCommand.validIdentifier($0) ? $0 : nil }
    }

    private static func isMusicApp(_ app: NSRunningApplication, parentBundleIdentifier: String? = nil) -> Bool {
        let category = app.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        return NotchPlaybackSource.isMusicApplication(bundleIdentifier: resolvedBundleIdentifier(for: app),
                                                      parentBundleIdentifier: parentBundleIdentifier, category: category)
    }

    private static func makeTarget(_ app: NSRunningApplication) -> Target? {
        guard !app.isTerminated, let identifier = resolvedBundleIdentifier(for: app) else { return nil }
        // The local path belongs to the framework. Only a private copy may
        // be bound to this process, and no destination is shared across scans.
        func copyLocalPath() -> NSObject? {
            let local = NSSelectorFromString("localPlayerPath")
            guard let factory = NSClassFromString("MRPlayerPath"), class_getClassMethod(factory, local) != nil,
                  let shared = (factory as AnyObject).perform(local)?.takeUnretainedValue() as? NSObject else { return nil }
            return shared.copy() as? NSObject
        }
        func makeClient() -> NSObject? {
            let initialize = NSSelectorFromString("initWithBundleIdentifier:")
            guard let factory = NSClassFromString("MRClient"), class_getInstanceMethod(factory, initialize) != nil,
                  let instance = (factory as AnyObject).perform(NSSelectorFromString("alloc"))?.takeRetainedValue() else { return nil }
            return instance.perform(initialize, with: identifier)?.takeUnretainedValue() as? NSObject
        }

        let bind = NSSelectorFromString("setClient:")
        let player = NSSelectorFromString("setPlayer:")
        let process = NSSelectorFromString("setProcessIdentifier:")
        guard let path = copyLocalPath(), let client = makeClient(), client.responds(to: process),
              path.responds(to: bind), path.responds(to: player) else { return nil }
        typealias SetPID = @convention(c) (AnyObject, Selector, Int32) -> Void
        let assign = unsafeBitCast(client.method(for: process), to: SetPID.self)
        assign(client, process, app.processIdentifier)
        path.perform(bind, with: client)

        // Nil resolves this app's active player; "default" is a different player
        // for apps which publish multiple sessions.
        path.perform(player, with: nil)
        return Target(pid: app.processIdentifier, bundleIdentifier: identifier, path: path)
    }
}
