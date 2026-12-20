// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Collect native replies by callback and route commands through one validation path.

// Reads the system Now Playing session and prints it as one JSON line.
//
// Since macOS 15.4 MediaRemote answers `MRMediaRemoteGetNowPlayingInfo` with
// nothing unless the calling process carries Apple's own signature, so the
// app cannot read it in-process any more. `/usr/bin/perl` is a platform
// binary and can; `Resources/now-playing.pl` loads this library into perl
// with DynaLoader and calls `yqutilities_now_playing_get`. The app runs that
// through `BoundedProcessRunner` and parses the line
// (`RadialNowPlayingSupport.adapterReply`). Nothing here is linked into the
// app: the library is built and signed on its own by build.sh.

import AppKit
import Foundation

private typealias InfoCallback = @convention(block) (NSDictionary?) -> Void
private typealias InfoFunction = @convention(c) (DispatchQueue, @escaping InfoCallback) -> Void
private typealias PIDCallback = @convention(block) (Int32) -> Void
private typealias PIDFunction = @convention(c) (DispatchQueue, @escaping PIDCallback) -> Void
private typealias DisplayIDCallback = @convention(block) (NSString?) -> Void
private typealias DisplayIDFunction = @convention(c) (DispatchQueue, @escaping DisplayIDCallback) -> Void
private typealias IsPlayingCallback = @convention(block) (Bool) -> Void
private typealias IsPlayingFunction = @convention(c) (DispatchQueue, @escaping IsPlayingCallback) -> Void

/// Artwork travels base64-encoded on one line; anything past this is dropped
/// rather than pushed through the pipe. Same cap as
/// `RadialNowPlayingSupport.maximumArtworkBytes`, which the app applies to
/// the decoded bytes; the bridge's pipe cap is sized from it (base64 is 4/3
/// of the bytes) and has to move with it.
let maximumArtworkBytes = 12 * 1_024 * 1_024
// Only the watch process enables this cache. Its reads run serially.
private var watching = false
private var previousArtwork: Data?
/// Watch only: where the last reply put its recording, by the sample it read.
private var lastPosition: (revision: UUID, sample: Double, timestamp: Date?, elapsed: Double, rate: Double, at: Date)?
/// Set by the watch process: schedules another read at a system uptime.
private var readAt: ((TimeInterval) -> Void)?

func function<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
    guard let handle, let symbol = dlsym(handle, name) else { return nil }
    return unsafeBitCast(symbol, to: type)
}

private let emissionLock = NSLock()

/// JSONSerialization raises an Objective-C exception on NaN or infinity,
/// which `try?` cannot catch. A player can report either for a live stream,
/// so such a number is left out; any other invalid value reads as an error.
func encodedReply(_ reply: [String: Any]) -> Data {
    var fields = reply
    for (key, value) in reply where (value as? Double)?.isFinite == false {
        fields.removeValue(forKey: key)
    }
    if JSONSerialization.isValidJSONObject(fields), let line = try? JSONSerialization.data(withJSONObject: fields) {
        return line
    }
    return Data(#"{"error":"json"}"#.utf8)
}

/// Where a song sampled `age` seconds ago is now, and the rate the island
/// moves it at. A player can update its rate a step late or never, so its own
/// playing state, when known, wins over a rate that contradicts it. The song
/// then holds still at the sample, or at `continuing`, where the last reply
/// had it while the player kept the same sample. A playing song without a
/// rate may be buffering, so it moves only once the player reports one.
func playbackPosition(elapsed: Double, age: TimeInterval, rate: Double, isPlaying: Bool?,
                      continuing: Double? = nil) -> (elapsed: Double, rate: Double) {
    let forward = max(0, rate)
    switch isPlaying {
    case true where forward == 0, false where forward > 0: return (continuing ?? elapsed, 0)
    default: return (elapsed + age * forward, forward)
    }
}

/// Writes where `sample` puts the song into the reply. Any player's change
/// reads the followed one again, and a sample it has not replaced must not
/// send its song back to where that sample was taken.
func settlePosition(_ reply: inout [String: Any], sample: (elapsed: Double, timestamp: Date?),
                    revision: UUID?, now: Date = Date()) {
    func age(_ date: Date) -> TimeInterval { max(0, now.timeIntervalSince(date)) }
    let rateKey = "kMRMediaRemoteNowPlayingInfoPlaybackRate"
    let state = reply["isPlaying"] as? Bool
    var carry: Double?
    if let previous = lastPosition, previous.revision == revision,
       sample.timestamp == previous.timestamp && sample.elapsed == previous.sample {
        carry = previous.elapsed + age(previous.at) * previous.rate
    }

    let position = playbackPosition(elapsed: sample.elapsed, age: sample.timestamp.map(age) ?? 0,
                                    rate: reply[rateKey] as? Double ?? 0, isPlaying: state, continuing: carry)
    reply["kMRMediaRemoteNowPlayingInfoElapsedTime"] = position.elapsed
    if state != nil { reply[rateKey] = position.rate }
    lastPosition = revision.map { ($0, sample.elapsed, sample.timestamp, position.elapsed, position.rate, now) }
}

func emit(_ reply: [String: Any]) {
    var line = encodedReply(reply)
    line.append(0x0A)
    emissionLock.withLock { FileHandle.standardOutput.write(line) }
}

private final class PlaybackRead {
    typealias Sample = (elapsed: Double, timestamp: Date?)
    private let lock = NSLock()
    private var reply: [String: Any] = [:]
    private var sample: Sample?
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.now-playing-adapter")
    private let metadata = DispatchGroup()
    private let capabilities = DispatchGroup()
    private let state = DispatchGroup()

    private func record(_ key: String, _ value: Any?) {
        if let value { lock.withLock { reply[key] = value } }
    }

    private func receive(_ info: NSDictionary?) {
        defer { metadata.leave() }
        let prefix = "kMRMediaRemoteNowPlayingInfo"
        var fields = [String: Any]()
        for property in ["Title", "Artist", "Album"] {
            let key = prefix + property
            fields[key] = info?[key] as? String
        }
        for property in ["Duration", "PlaybackRate"] {
            let key = prefix + property
            fields[key] = (info?[key] as? NSNumber)?.doubleValue
        }
        let artwork = info?[prefix + "ArtworkData"] as? Data
        if watching {
            fields["itemIdentifier"] = info?[prefix + "ContentItemIdentifier"] as? String
        }
        if watching && artwork != nil && artwork == previousArtwork {
            fields["artworkUnchanged"] = true
        } else if let artwork, (1...maximumArtworkBytes).contains(artwork.count) {
            fields["artworkBase64"] = artwork.base64EncodedString()
        }
        if watching { previousArtwork = artwork }
        let elapsed = (info?[prefix + "ElapsedTime"] as? NSNumber)?.doubleValue
        lock.withLock {
            reply.merge(fields) { _, incoming in incoming }
            sample = elapsed.map { ($0, info?[prefix + "Timestamp"] as? Date) }
        }
    }

    private func readGlobal(_ handle: UnsafeMutableRawPointer?, getInfo: InfoFunction) {
        getInfo(queue, receive)
        if let pid = function(handle, "MRMediaRemoteGetNowPlayingApplicationPID", as: PIDFunction.self) {
            metadata.enter()
            pid(queue) { [self] in record("pid", $0); metadata.leave() }
        }
        if let display = function(handle, "MRMediaRemoteGetNowPlayingApplicationDisplayID", as: DisplayIDFunction.self) {
            metadata.enter()
            display(queue) { [self] in record("displayID", $0 as String?); metadata.leave() }
        }
        if let playing = function(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying", as: IsPlayingFunction.self) {
            metadata.enter()
            playing(queue) { [self] in record("isPlaying", $0); metadata.leave() }
        }
    }

    private func readCommands(_ handle: UnsafeMutableRawPointer?, for player: NotchNativePlayback.Target) {
        typealias ID = @convention(c) (AnyObject) -> Int32
        typealias Enabled = @convention(c) (AnyObject) -> Bool
        guard let id = function(handle, "MRMediaRemoteCommandInfoGetCommand", as: ID.self),
              let enabled = function(handle, "MRMediaRemoteCommandInfoGetEnabled", as: Enabled.self) else { return }
        capabilities.enter()
        NotchNativePlayback.supportedCommands(player, queue: queue) { [self] commands in
            guard let commands else { capabilities.leave(); return }
            let keys: [Int32: String] = [0: "canPlay", 1: "canPause", 24: "canSeek", 4: "canSkipNext", 5: "canSkipPrevious"]
            let seek = NotchNativePlayback.stringConstant("kMRMediaRemoteOptionPlaybackPosition") != nil
            var active = Set<Int32>()
            for value in commands {
                let code = id(value as AnyObject)
                guard keys[code] != nil, code != 24 || seek else { continue }
                if enabled(value as AnyObject) { active.insert(code) }
            }
            lock.withLock {
                for (code, key) in keys { reply[key] = active.contains(code) }
            }
            capabilities.leave()
            updateCommand(player)
        }
    }

    private func updateCommand(_ player: NotchNativePlayback.Target) {
        let latest = lock.withLock { reply }
        NotchNativePlayback.updatePlayPauseCommand(for: player, info: latest)
    }

    func run(handle: UnsafeMutableRawPointer?, getInfo: InfoFunction, player: NotchNativePlayback.Target?) {
        metadata.enter()
        if let player {
            NotchNativePlayback.readInfo(player, artwork: true, queue: queue, completion: receive)
            record("pid", player.pid)
            record("displayID", player.applicationBundleIdentifier ?? player.bundleIdentifier)
            state.enter()
            NotchNativePlayback.readPlaybackState(player, queue: queue) { [self] in
                record("isPlaying", $0)
                state.leave()
            }
            readCommands(handle, for: player)
        } else {
            readGlobal(handle, getInfo: getInfo)
        }

        if watching {
            guard metadata.wait(timeout: .now() + 2) == .success else {
                emit(["error": "metadata timeout"])
                exit(1)
            }
            _ = capabilities.wait(timeout: .now() + 0.2)
            _ = state.wait(timeout: .now() + 0.2)
        } else {
            metadata.wait()
        }
        let (fields, position) = lock.withLock { (reply, sample) }
        var output = fields
        let revision = watching ? NotchNativePlayback.publish(player, info: fields)?.revision : nil
        if let revision {
            output["playbackRevision"] = revision.uuidString
            let target = NotchNativePlayback.target
            output["canSendCommandsDirectly"] = target?.allowsDirectCommands == true
                && (target?.itemIdentifier != nil || target?.requiresCurrentPlayer == true)
        }
        if let position {
            settlePosition(&output, sample: position, revision: revision)
        } else {
            lastPosition = nil
        }
        if let player {
            // A capability callback can finish between copying the fields and publishing.
            updateCommand(player)
            output.merge(NotchNativePlayback.sourceReply) { _, source in source }
        }
        emit(output)
        if watching { NotchNativeQueue.observe(output) }
    }
}

/// Entry point called from perl. Prints exactly one line and returns.
@_cdecl("yqutilities_now_playing_get")
public func yqutilitiesNowPlayingGet() {
    let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
    guard let getInfo = function(handle, "MRMediaRemoteGetNowPlayingInfo", as: InfoFunction.self) else {
        emit(["error": "MRMediaRemoteGetNowPlayingInfo unavailable"])
        return
    }
    let selected = watching ? NotchNativePlayback.select() : nil
    // No player may report a change while the chosen source waits for its
    // next track. Read again when that wait ends, so the release shows.
    if watching, let release = NotchNativePlayback.pendingRelease { readAt?(release) }
    if watching, selected == nil {
        NotchNativePlayback.publish(nil)
        previousArtwork = nil
        emit(NotchNativePlayback.sourceReply.merging(["isPlaying": false]) { _, new in new })
        NotchNativeQueue.observe([:])
        return
    }
    PlaybackRead().run(handle: handle, getInfo: getInfo, player: selected)
}

/// One adapter process while a music surface is subscribed. Native change
/// notifications replace polling; closing stdin also ends it if the app exits.
@_cdecl("yqutilities_now_playing_watch_all")
public func yqutilitiesNowPlayingWatchAll() {
    NotchNativePlayback.includeOtherPlayers = true
    yqutilitiesNowPlayingWatch()
}

@_cdecl("yqutilities_now_playing_watch")
public func yqutilitiesNowPlayingWatch() {
    typealias Register = @convention(c) (DispatchQueue) -> Void
    let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
    guard let register = function(handle, "MRMediaRemoteRegisterForNowPlayingNotifications", as: Register.self) else {
        emit(["error": "notifications unavailable"])
        return
    }
    watching = true
    register(.main)
    let pump = PlaybackWatch()

    let names = ["kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                 "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                 "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                 "kMRMediaRemotePlayerNowPlayingInfoDidChangeNotification",
                 "kMRMediaRemoteNowPlayingPlayerStateDidChange",
                 "kMRMediaRemoteNowPlayingApplicationClientStateDidChange",
                 // Play and pause of any player, not only the system's current one.
                 "kMRMediaRemotePlayerIsPlayingDidChangeNotification"]
        // Its name differs from the symbol's (a leading underscore on 27.2).
        + [NotchNativePlayback.stringConstant("kMRMediaRemotePlayerPlaybackStateDidChangeNotification")].compactMap { $0 }
    readAt = pump.scheduleRelease
    let registrations = names.map { (NotificationCenter.default, Notification.Name($0)) }
        + [(NSWorkspace.shared.notificationCenter, NSWorkspace.didTerminateApplicationNotification)]
    let observers = registrations.map { center, event in
        center.addObserver(forName: event, object: nil, queue: .main) { _ in pump.refresh() }
    }
    FileHandle.standardInput.readabilityHandler = { input in
        let bytes = input.availableData
        guard !bytes.isEmpty else { exit(0) }
        DispatchQueue.main.async { pump.receive(bytes) }
    }
    pump.start()
    withExtendedLifetime(observers) { RunLoop.main.run() }
}

// Event coalescing and framing stay on main. Commands and reads share a
// serial queue so a command always sees the result of the preceding read.
private final class PlaybackWatch {
    private let reader = DispatchQueue(label: "com.yqsoftware.utilities.now-playing-watch")
    private var pending: DispatchWorkItem?
    private var commands = NotchPlaybackCommandFramer()

    func start() {
        reader.async { yqutilitiesNowPlayingGet() }
    }

    func receive(_ bytes: Data) {
        for frame in commands.append(bytes) {
            if let request = frame {
                reader.async { sendPlaybackCommand(request) }
            } else {
                emit(["sent": false])
            }
        }
    }

    func scheduleRelease(_ uptime: TimeInterval) {
        let remaining = max(0, uptime - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { self.refresh() }
    }

    func refresh() {
        pending?.cancel()
        let next = DispatchWorkItem { yqutilitiesNowPlayingGet() }
        pending = next
        reader.asyncAfter(deadline: .now() + 0.12, execute: next)
    }
}

private func sendPlaybackCommand(_ request: NotchPlaybackRequest) {
    func transport(_ code: (NotchNativePlayback.Target) -> Int32, position: Double? = nil) {
        guard let context = request.context, let route = NotchNativePlayback.validatedTarget(for: context) else {
            emit(["sent": false])
            return
        }
        var options: CFDictionary?
        if let position {
            guard let key = NotchNativePlayback.stringConstant("kMRMediaRemoteOptionPlaybackPosition") else {
                emit(["sent": false])
                return
            }
            options = [key: position] as CFDictionary
        }
        let delivered = NotchNativePlayback.send(code(route), options: options, to: route)
        emit(["sent": delivered])
    }

    switch request.command {
    case .toggle: transport { $0.playPauseCommand }
    case .next: transport { _ in 4 }
    case .previous: transport { _ in 5 }
    case .seek(let seconds): transport({ _ in 24 }, position: seconds)
    case .queue(let id): NotchNativeQueue.configure(id)
    case .queueStop: NotchNativeQueue.configure(nil)
    case .queuePlay(let item): NotchNativeQueue.play(item)
    case .validate(let id, let context):
        let valid = NotchNativePlayback.validatedTarget(for: context) != nil
        emit(["validationRequest": id.uuidString, "validationOK": valid])
    case .source(let selection):
        NotchNativeQueue.configure(nil)
        NotchNativePlayback.choose(selection)
        yqutilitiesNowPlayingGet()
    }
}
