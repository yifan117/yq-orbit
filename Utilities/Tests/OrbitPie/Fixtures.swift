// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit
import SwiftUI

// Insert models
enum DefaultsKey {
    static let scrollSpeedEnabled = "enabled", scrollSpeedModifier = "modifier", scrollSpeedMultiplier = "multiplier"
    static let focusFollowsMouseEnabled = "focus"
}
struct ScrollSpeedPreferences {
    let modifier: ScrollHorizontalModifier?
    let multiplier: Int
    // Insert speed
}
extension NowPlayingOpenContract.Application {
    // Insert open
}

// Explicit steps let a notification invalidate work between discovery and publication.
final class Queue {
    static let main = Queue(), worker = Queue()
    static func global(qos: DispatchQoS.QoSClass) -> Queue {
        precondition(qos == .utility)
        return worker
    }
    private var tasks: [() -> Void] = []
    var empty: Bool { tasks.isEmpty }
    func async(_ action: @escaping () -> Void) { tasks.append(action) }
    func asyncAfter(deadline: DispatchTime, execute: DispatchWorkItem) { async { execute.perform() } }
    func sync(execute: () -> Bool) -> Bool { execute() }
    func step() { tasks.removeFirst()() }
}

final class Monitors {
    typealias DispatchQueue = Queue
    final class NSPanel {}
    final class NSEvent {
        typealias EventTypeMask = AppKit.NSEvent.EventTypeMask
        let window: NSPanel?
        init(_ window: NSPanel?) { self.window = window }
        static var local: ((NSEvent) -> NSEvent?)!
        static var global: ((NSEvent) -> Void)!
        static var removed = [Int]()
        static func removeMonitor(_ token: Any) { removed.append(token as! Int) }
        static func addLocalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
            precondition(mask == [.leftMouseDown, .rightMouseDown, .otherMouseDown])
            local = handler
            return 1
        }
        static func addGlobalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
            precondition(mask == [.leftMouseDown, .rightMouseDown, .otherMouseDown])
            global = handler
            return 2
        }
    }
    final class NSWorkspace {
        static let shared = NSWorkspace(), didActivateApplicationNotification = Notification.Name("activation")
        let notificationCenter = NotificationCenter()
    }
    var eventMonitors = [Any]()
    var activationObserver: NSObjectProtocol?
    var count = 0
    func dismissDetails() { count += 1 }
    // Insert monitors
    func check(_ suite: TestSuite) {
        let panel = NSPanel()
        installMonitors(for: panel)
        installMonitors(for: panel)
        defer { removeMonitors() }
        let inside = NSEvent(panel), outside = NSEvent(nil)
        suite.expect(NSEvent.removed == [1, 2] && NSEvent.local(inside) === inside && count == 0, "replace monitors, keep inside clicks")
        suite.expect(NSEvent.local(outside) === outside && count == 1, "outside event passes through")
        NSEvent.global(outside)
        suite.expect(count == 1, "global click is deferred")
        Queue.main.step()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        suite.expect(count == 3, "only one activation observer survives")
    }
}

enum Icons {
    typealias DispatchQueue = Queue
    static let maxDownloadBytes = 123
    static var response: Result<Data, Error> = .failure(FaviconError.invalidURL)
    static var requests = 0, decodes = 0
    struct FaviconDownload {
        let url: URL
        let byteLimit: Int
        let completion: (Result<Data, Error>) -> Void
        func start() {
            requests += 1
            precondition(byteLimit == maxDownloadBytes && url.absoluteString == "https://example.invalid/favicon.ico")
            completion(response)
        }
    }
    struct NSImage {
        let size: CGSize
        init?(data: Data) {
            decodes += 1
            guard let width = data.first else { return nil }
            size = CGSize(width: Int(width), height: 1)
        }
    }
    static func sourceDimensionsAreSafe(_ bytes: Data) -> Bool { bytes.first != 255 }
    static func scaledPNGData(from image: NSImage) -> Data? { image.size.width == 2 ? Data([42]) : nil }
    // Insert icon
    static func check(_ suite: TestSuite) {
        func fetch(_ raw: String = "example.invalid/path") -> Result<Data, Error> {
            var replies = [Result<Data, Error>]()
            fetchFavicon(for: raw) { replies.append($0) }
            precondition(replies.isEmpty)
            Queue.main.step()
            precondition(replies.count == 1 && Queue.main.empty)
            return replies[0]
        }
        guard case .failure(FaviconError.invalidURL) = fetch("file:///x") else { fatalError() }
        suite.expect(requests == 0, "invalid scheme does not start a transfer")
        for bytes: Data? in [nil, Data([255]), Data(), Data([0]), Data([1])] {
            if let bytes { response = .success(bytes) }
            guard case .failure(FaviconError.notFound) = fetch() else { fatalError() }
        }
        suite.expect(decodes == 3, "transport failures and unsafe sizes skip decoding")
        response = .success(Data([2]))
        suite.expect((try? fetch().get()) == Data([42]), "delivers scaled data")
    }
}
