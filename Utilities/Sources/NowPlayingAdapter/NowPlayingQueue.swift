// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Coordinate pending reads and validate queue snapshots and actions.

import Foundation
import ImageIO
import ObjectiveC

/// The queue stays inside the existing isolated adapter. No request, timer or
/// retained player object survives closing the queue surface.
enum NotchNativeQueue {
    private static let work = DispatchQueue(label: "com.yqsoftware.utilities.now-playing-queue")
    private static let callbacks = DispatchQueue(label: "com.yqsoftware.utilities.now-playing-queue-callbacks")
    private static let covers = DispatchQueue(label: "com.yqsoftware.utilities.now-playing-queue-covers")
    private static let coverPixels = 96
    private static let maximumCoverBytes = 64 * 1_024
    private static var coverToken: UUID?
    private static var requestID: UUID?
    private static var identity: Identity?
    private static var revision = UUID()
    private static let lifetimeLock = NSLock()
    private static var desiredRequest: UUID?
    private enum Refresh { case idle, scheduled, reading }
    private static var refreshState = Refresh.idle

    private static var observer: NSObjectProtocol?
    private static let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)

    private struct Identity: Equatable {
        let pid: Int32
        let item: String

        init(pid: Int32, item: String) {
            self.pid = pid
            self.item = item
        }

        init?(info: [String: Any]) {
            guard let pid = info["pid"] as? Int32, let item = info["itemIdentifier"] as? String else { return nil }
            self.init(pid: pid, item: item)
        }
    }

    private struct Snapshot {
        let target: NotchNativePlayback.Target
        let identity: Identity
        let items: [[String: Any]]
        let canPlay: Bool
        var currentCover: Data? = nil
    }

    static func configure(_ id: UUID?) {
        lifetimeLock.withLock { desiredRequest = id }
        work.async {
            guard lifetimeLock.withLock({ desiredRequest == id }) else { return }
            let center = NotificationCenter.default
            if let observer { center.removeObserver(observer) }
            observer = nil
            requestID = id
            revision = UUID()
            guard id != nil else { return }
            let change = Notification.Name("kMRMediaRemoteNowPlayingPlaybackQueueDidChangeNotification")
            observer = center.addObserver(forName: change, object: nil, queue: nil) { _ in refresh() }
            refreshNow()
        }
    }

    static func observe(_ info: [String: Any]) {
        guard lifetimeLock.withLock({ desiredRequest != nil }) else { return }
        let incoming = Identity(info: info)
        work.async {
            if incoming == identity { return }
            identity = incoming
            revision = UUID()
            refreshNow()
        }
    }

    // Notifications before the read share its result. Notifications during
    // the read reserve one more turn behind any queued user commands.
    static func refresh() {
        let schedule = lifetimeLock.withLock {
            guard desiredRequest != nil else { return false }
            defer { refreshState = .scheduled }
            return refreshState == .idle
        }
        if schedule { work.async { drainRefresh() } }
    }

    private static func drainRefresh() {
        lifetimeLock.withLock { refreshState = .reading }
        refreshNow()
        let repeatRead = lifetimeLock.withLock {
            if refreshState == .scheduled && desiredRequest != nil { return true }
            refreshState = .idle
            return false
        }
        if repeatRead { work.async { drainRefresh() } }
    }

    private static func refreshNow() {
        guard let id = requestID, isCurrent(id) else { return }
        let token = UUID()
        revision = token
        let result = readSnapshot(covers: false)
        guard isCurrent(id) else { return }
        emit(reply(id, result))
        guard result?.items.isEmpty == false else { return }
        readCovers(request: id, token: token)
    }

    private static func reply(_ request: UUID, _ snapshot: Snapshot?) -> [String: Any] {
        var reply: [String: Any] = ["queueRequest": request.uuidString, "queueAvailable": snapshot != nil]
        if let snapshot {
            reply["currentIdentifier"] = snapshot.identity.item
            reply["pid"] = snapshot.identity.pid
            reply["queueItems"] = snapshot.items
            reply["queueCanPlay"] = snapshot.canPlay
            reply["currentArtworkBase64"] = snapshot.currentCover?.base64EncodedString()
        }
        return reply
    }

    private static func readCovers(request: UUID, token: UUID) {
        lifetimeLock.withLock { coverToken = token }
        covers.async {
            let wanted = lifetimeLock.withLock { desiredRequest == request && coverToken == token }
            guard wanted, let enriched = readSnapshot(covers: true) else { return }
            work.async {
                if revision == token && requestID == request && isCurrent(request) {
                    emit(reply(request, enriched))
                }
            }
        }
    }

    static func play(_ selected: NotchQueueSelection) {
        work.async {
            let id = selected.requestID
            guard selected.isValid, id == requestID, isCurrent(id),
                  let queue = readSnapshot(covers: false), issue(selected, in: queue) else {
                emit(["queueAction": id.uuidString, "queueActionOK": false])
                return
            }
            verify(request: id, target: selected.itemIdentifier, pid: selected.pid, token: revision, attempts: 3)
        }
    }

    private static func issue(_ selection: NotchQueueSelection, in snapshot: Snapshot) -> Bool {
        // Duplicate identifiers always resolve to the first native occurrence.
        let item = selection.itemIdentifier
        guard snapshot.canPlay,
              let row = snapshot.items.first(where: { $0["id"] as? String == item }),
              let index = row["offset"] as? Int,
              selection.matches(pid: snapshot.identity.pid, currentIdentifier: snapshot.identity.item,
                                itemIdentifier: item, offset: index),
              let position = NotchNativePlayback.stringConstant("kMRMediaRemoteOptionPlaybackQueueOffset"),
              let identifier = NotchNativePlayback.stringConstant("kMRMediaRemoteOptionContentItemID") else { return false }
        guard isCurrent(selection.requestID), NotchNativePlayback.target?.pid == snapshot.target.pid else { return false }
        let options: [String: Any] = [position: index, identifier: item]
        return NotchNativePlayback.send(131, options: options as CFDictionary, to: snapshot.target)
    }

    private static func verify(request: UUID, target: String, pid: Int32, token: UUID, attempts: Int) {
        work.asyncAfter(deadline: .now() + 0.5) {
            guard request == requestID && isCurrent(request) else { return }
            let observed = currentIdentity()
            let success = observed == Identity(pid: pid, item: target)
            if !success && attempts > 1 && revision == token && observed?.pid == pid {
                verify(request: request, target: target, pid: pid, token: token, attempts: attempts - 1)
                return
            }
            emit(["queueAction": request.uuidString, "queueActionOK": success])
            refreshNow()
        }
    }

    // Only the waiting call consumes the value, and only after the callback
    // has finished writing. A timeout leaves no shared state for a late reply.
    private static func response<Value>(within seconds: TimeInterval,
                                        start: (@escaping (Value?) -> Void) -> Void) -> Value? {
        let done = DispatchSemaphore(value: 0)
        var result: Value?
        start { value in
            result = value
            done.signal()
        }
        return done.wait(timeout: .now() + seconds) == .success ? result : nil
    }

    private static func currentIdentity(target: NotchNativePlayback.Target? = NotchNativePlayback.target) -> Identity? {
        guard let target, target.isRunning else { return nil }
        return response(within: 1) { finish in
            NotchNativePlayback.readInfo(target, artwork: false, queue: callbacks) { info in
                guard let item = info?["kMRMediaRemoteNowPlayingInfoContentItemIdentifier"] as? String,
                      NotchPlaybackCommand.validIdentifier(item) else { finish(nil); return }
                finish(Identity(pid: target.pid, item: item))
            }
        }
    }

    private static func makeRequest(covers: Bool) -> NSObject? {
        typealias Create = @convention(c) (AnyObject, Selector, NSRange) -> Unmanaged<AnyObject>?
        let selector = NSSelectorFromString("defaultPlaybackQueueRequestWithRange:")
        guard let factory = NSClassFromString("MRPlaybackQueueRequest"),
              let method = class_getClassMethod(factory, selector),
              let encoding = method_getTypeEncoding(method), String(cString: encoding).contains("{_NSRange=QQ}") else { return nil }
        let create = unsafeBitCast(method_getImplementation(method), to: Create.self)
        let bounds = NSRange(location: 0, length: NotchQueueSelection.maximumItems + 1)
        guard let request = create(factory, selector, bounds)?.takeUnretainedValue() as? NSObject,
              setFlag(request, "setIncludeMetadata:"), setFlag(request, "setIncludeInfo:") else { return nil }
        if covers {
            for setter in ["setArtworkWidth:", "setArtworkHeight:"] {
                guard setDimension(request, setter, Double(coverPixels)) else { return nil }
            }
        }
        return request
    }

    private static func readSnapshot(covers: Bool) -> Snapshot? {
        typealias Read = @convention(c) (AnyObject, AnyObject, DispatchQueue,
            @escaping @convention(block) (AnyObject?, NSError?) -> Void) -> Void
        guard let target = NotchNativePlayback.target, let anchor = currentIdentity(target: target),
              let read = function(handle, "MRMediaRemoteRequestNowPlayingPlaybackQueueForPlayerSync", as: Read.self),
              let request = makeRequest(covers: covers) else { return nil }

        let answer: NSObject? = response(within: covers ? 3 : 1.5) { finish in
            read(request, target.path, callbacks) { result, error in
                finish(error == nil ? result as? NSObject : nil)
            }
        }
        func unchanged() -> Bool {
            currentIdentity(target: target) == anchor && NotchNativePlayback.target?.pid == target.pid
        }
        guard let answer, let items = object(answer, "contentItems") as? [NSObject],
              let playing = items.first, items.count <= NotchQueueSelection.maximumItems + 1,
              object(playing, "identifier") as? String == anchor.item, unchanged() else { return nil }

        // Filter after enumerating so unavailable tracks still occupy their native positions.
        let rows = items.indices.dropFirst().compactMap { row(items[$0], offset: $0, covers: covers) }
        let support = supportsPlayItem(target: target)
        // A missing capability response cannot rule out a shared, empty queue.
        if items.count == 1 && support == false { return nil }
        guard unchanged() else { return nil }
        let actionable = support == true && target.allowsDirectCommands && target.itemIdentifier != nil
        return Snapshot(target: target, identity: anchor, items: rows, canPlay: actionable,
                        currentCover: covers ? cover(of: playing) : nil)
    }

    private static func row(_ item: NSObject, offset: Int, covers: Bool) -> [String: Any]? {
        guard let id = object(item, "identifier") as? String, NotchPlaybackCommand.validIdentifier(id),
              let details = object(item, "metadata") as? NSObject else { return nil }
        func text(_ property: String) -> String {
            String((object(details, property) as? String ?? "").prefix(1024))
        }
        let title = text("title")
        guard !title.isEmpty else { return nil }
        var fields: [String: Any] = ["offset": offset, "id": id, "artist": text("trackArtistName"), "title": title]
        if covers { fields["artworkBase64"] = cover(of: item)?.base64EncodedString() }
        return fields
    }

    private static func supportsPlayItem(target: NotchNativePlayback.Target) -> Bool? {
        typealias ID = @convention(c) (AnyObject) -> Int32
        typealias Enabled = @convention(c) (AnyObject) -> Bool
        guard let id = function(handle, "MRMediaRemoteCommandInfoGetCommand", as: ID.self),
              let enabled = function(handle, "MRMediaRemoteCommandInfoGetEnabled", as: Enabled.self) else { return nil }
        return response(within: 0.3) { finish in
            NotchNativePlayback.supportedCommands(target, queue: callbacks) { commands in
                finish(commands.map { commands in
                    commands.contains(where: { id($0 as AnyObject) == 131 && enabled($0 as AnyObject) })
                })
            }
        }
    }

    private static func cover(of item: NSObject) -> Data? {
        guard let artwork = object(item, "artwork") as? NSObject,
              let data = object(artwork, "imageData") as? Data, !data.isEmpty, data.count <= maximumArtworkBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: coverPixels
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= maximumCoverBytes else { return nil }
        return output as Data
    }

    private static func object(_ value: NSObject, _ name: String) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard value.responds(to: selector) else { return nil }
        return value.perform(selector)?.takeUnretainedValue()
    }

    private static func setFlag(_ object: NSObject, _ name: String) -> Bool {
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: object), selector),
              let encoding = method_getTypeEncoding(method), String(cString: encoding).hasPrefix("v20@0:8B16") else { return false }
        unsafeBitCast(method_getImplementation(method), to: Set.self)(object, selector, true)
        return true
    }

    private static func setDimension(_ object: NSObject, _ name: String, _ value: Double) -> Bool {
        typealias Set = @convention(c) (AnyObject, Selector, Double) -> Void
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: object), selector),
              let encoding = method_getTypeEncoding(method), String(cString: encoding).hasPrefix("v24@0:8d16") else { return false }
        unsafeBitCast(method_getImplementation(method), to: Set.self)(object, selector, value)
        return true
    }

    private static func isCurrent(_ request: UUID) -> Bool {
        lifetimeLock.withLock { desiredRequest == request }
    }
}
