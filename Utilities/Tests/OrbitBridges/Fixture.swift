// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Simulate queue and playback replies.

@objc(OrbitFixtureRequest)
final class QueueRequest: NSObject {
    @objc var includeMetadata = false
    @objc var includeInfo = false
    @objc var artworkWidth = 0.0
    @objc var artworkHeight = 0.0
    static let instance = QueueRequest()

    @objc(defaultPlaybackQueueRequestWithRange:)
    class func make(_ range: NSRange) -> QueueRequest {
        precondition(range == NSRange(location: 0, length: NotchQueueSelection.maximumItems + 1))
        return instance
    }
}

final class Track: NSObject {
    @objc let identifier: String
    @objc var metadata: NSObject { self }
    @objc let title: String
    @objc var trackArtistName: String { "Artist" }

    init(_ identifier: String, _ title: String = "Title") {
        self.identifier = identifier
        self.title = title
    }
}

final class Playlist: NSObject {
    @objc var contentItems = [Track("A"), Track("invalid", ""), Track("B", String(repeating: "a", count: 1025))]
}

let playlist = Playlist()
var output = [String: Any]()
func emit(_ fields: [String: Any]) { output = fields }

enum NotchNativePlayback {
    struct Target {
        let pid: Int32 = 42
        let bundleIdentifier = "fixture"
        let applicationBundleIdentifier: String? = "fixture.parent"
        let path = NSObject()
        let itemIdentifier: String? = "A"
        let isRunning = true
        let allowsDirectCommands = true
        let requiresCurrentPlayer = false
    }

    static let target: Target? = Target()
    static let pendingRelease: TimeInterval? = nil
    static let sourceReply = ["sourceIsAutomatic": true]
    static var commands: NSArray? = [0, 4, 24, 131]
    static var changeOnCommandRead = false
    static var item = "A"
    static var deliveries = 0

    static func select() -> Target? { target }
    static func stringConstant(_ name: String) -> String? { name }
    static func updatePlayPauseCommand(for target: Target, info: [String: Any]) {}
    @discardableResult
    static func publish(_ target: Target?, info: [String: Any] = [:]) -> NotchPlaybackContext? {
        target.map { NotchPlaybackContext(pid: $0.pid, revision: UUID()) }
    }
    static func readInfo(_ target: Target, artwork: Bool, queue: DispatchQueue,
                         completion: @escaping (NSDictionary?) -> Void) {
        completion(["kMRMediaRemoteNowPlayingInfoContentItemIdentifier": item,
                    "kMRMediaRemoteNowPlayingInfoTitle": "Song",
                    "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0,
                    "kMRMediaRemoteNowPlayingInfoElapsedTime": 30.0,
                    "kMRMediaRemoteNowPlayingInfoArtworkData": Data([1, 2, 3])])
    }
    static func readPlaybackState(_ target: Target, queue: DispatchQueue, completion: @escaping (Bool?) -> Void) {
        completion(false)
    }
    static func supportedCommands(_ target: Target, queue: DispatchQueue, completion: @escaping (NSArray?) -> Void) {
        if changeOnCommandRead { item = "B" }
        completion(commands)
    }
    static func send(_ command: Int32, options: CFDictionary, to target: Target) -> Bool {
        deliveries += 1
        return false
    }
}

func function<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
    switch name {
    case "MRMediaRemoteRequestNowPlayingPlaybackQueueForPlayerSync":
        let read: @convention(c) (AnyObject, AnyObject, DispatchQueue,
            @escaping @convention(block) (AnyObject?, NSError?) -> Void) -> Void = { request, _, _, finish in
            let fixture = request as! QueueRequest
            precondition(fixture.includeMetadata && fixture.includeInfo)
            finish(playlist, nil)
        }
        return unsafeBitCast(read, to: T.self)
    case "MRMediaRemoteCommandInfoGetCommand":
        let id: @convention(c) (AnyObject) -> Int32 = { ($0 as! NSNumber).int32Value }
        return unsafeBitCast(id, to: T.self)
    case "MRMediaRemoteCommandInfoGetEnabled":
        let enabled: @convention(c) (AnyObject) -> Bool = { _ in true }
        return unsafeBitCast(enabled, to: T.self)
    case "MRMediaRemoteGetNowPlayingInfo":
        let info: InfoFunction = { _, done in done(["kMRMediaRemoteNowPlayingInfoTitle": "Global"]) }
        return unsafeBitCast(info, to: T.self)
    default: return nil
    }
}

extension NotchNativeQueue {
    static func check(_ suite: TestSuite) {
        let id = UUID()
        let result = readSnapshot(covers: true)
        suite.expect(result?.items.count == 1 && result?.canPlay == true &&
                     result?.items.first?["offset"] as? Int == 2 &&
                     (result?.items.first?["title"] as? String)?.count == 1024,
                     "skipping a missing title preserves native offsets and bounds long labels")
        suite.expect(QueueRequest.instance.artworkWidth == 96 && QueueRequest.instance.artworkHeight == 96,
                     "artwork requests use the native thumbnail size")

        requestID = id
        desiredRequest = id
        for offset in [1, 2] {
            play(.init(requestID: id, pid: 42, currentIdentifier: "A", itemIdentifier: "B", offset: offset))
            work.sync {}
            suite.expect(output["queueActionOK"] as? Bool == false && NotchNativePlayback.deliveries == offset - 1,
                         "only the matching row reaches transport and rejection is reported")
        }
        requestID = nil
        desiredRequest = nil
        NotchNativePlayback.changeOnCommandRead = true
        suite.expect(readSnapshot(covers: false) == nil, "advancing during capability lookup invalidates the queue")
        NotchNativePlayback.changeOnCommandRead = false
        NotchNativePlayback.item = "A"
        playlist.contentItems = [Track("A")]
        NotchNativePlayback.commands = []
        suite.expect(readSnapshot(covers: false) == nil, "current song alone with no play command is unavailable")
        NotchNativePlayback.commands = nil
        suite.expect(readSnapshot(covers: false)?.canPlay == false, "unknown command support leaves the queue read-only")
        playlist.contentItems = Array(repeating: Track("A"), count: NotchQueueSelection.maximumItems + 2)
        suite.expect(readSnapshot(covers: false) == nil, "oversize native answers are discarded")
    }
}

let suite = TestSuite()
yqutilitiesNowPlayingGet()
suite.expect(output["kMRMediaRemoteNowPlayingInfoTitle"] as? String == "Global" && output["pid"] == nil,
             "one-shot reads accept global metadata without optional symbols")
watching = true
yqutilitiesNowPlayingGet()
suite.expect(output["displayID"] as? String == "fixture.parent" && output["pid"] as? Int32 == 42 &&
             output["artworkBase64"] as? String == "AQID" && output["canSeek"] as? Bool == true &&
             output["canPause"] as? Bool == false && output["canSkipNext"] as? Bool == true &&
             output["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double == 0,
             "watched reads use the parent for display, the exact PID for commands and the reported pause state")
yqutilitiesNowPlayingGet()
suite.expect(output["artworkUnchanged"] as? Bool == true && output["artworkBase64"] == nil,
             "a repeated cover is acknowledged without another payload")
NotchNativeQueue.check(suite)
suite.finish()
