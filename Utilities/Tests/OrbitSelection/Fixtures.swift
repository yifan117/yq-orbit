// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

@MainActor
final class Storage {
    var storageDirectory: URL?
    let decoder = JSONDecoder()

    func check(_ suite: TestSuite, directory: URL) throws {
        func refused() -> Bool {
            do { _ = try loadRecords() }
            catch ScreenshotShareError.localStorage { return true }
            catch { return false }
            return false
        }
        suite.expect(refused(), "An unavailable store must block a new upload")
        storageDirectory = directory
        suite.expect(try loadRecords().isEmpty, "A fresh store has no links")
        let file = directory.appendingPathComponent("records.json")
        let entry = ScreenshotShareRecord(id: "a", endpoint: URL(string: "https://example.invalid")!,
                                          expiresAt: Date(timeIntervalSinceReferenceDate: 1), deleteToken: "fixture")
        let rows = [entry, entry]
        try JSONEncoder().encode(rows).write(to: file)
        suite.expect(try loadRecords() == rows, "Loading preserves expired and duplicate tokens for reconciliation")
        let valid = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        let damaged = Data("[\(valid),{}]".utf8)
        try damaged.write(to: file)
        suite.expect(refused(), "A partial record invalidates the whole index")
        suite.expect(try Data(contentsOf: file) == damaged, "Failed reads leave private records untouched")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        suite.expect(refused(), "An unreadable index is different from a missing file")
    }
}

var trusted = false
func AXIsProcessTrusted() -> Bool { trusted }
struct AXUIElement {
    let id: CGWindowID?
    let role: String?
    init(_ id: CGWindowID?, _ role: String? = nil) { self.id = id; self.role = role }
}
enum AXWindowResolver {
    static func windowID(for element: AXUIElement) -> CGWindowID? { element.id }
}

enum Capture {
    static let kAXWindowsAttribute = "AXWindows"
    static let kAXSubroleAttribute = "AXSubrole"
    static let kAXStandardWindowSubrole = "AXStandardWindow"
    static var windows: [AXUIElement]?
    static var owners: [pid_t] = []
    static func AXUIElementCreateApplication(_ pid: pid_t) -> pid_t {
        owners.append(pid)
        return pid
    }
    static func accessibilityElements(_ app: pid_t, _ attribute: CFString) -> [AXUIElement]? {
        attribute as String == "AXWindows" ? windows : nil
    }
    static func accessibilityString(_ window: AXUIElement, _ attribute: CFString) -> String? {
        attribute as String == "AXSubrole" ? window.role : nil
    }
    static func check(_ suite: TestSuite) {
        func confirm(_ ids: [CGWindowID]) -> Set<CGWindowID>? {
            accessibilityAttachedWindowIDs(targetWindowID: 1, ownerPID: 42, candidateWindowIDs: ids)
        }
        suite.expect(confirm([2]) == nil && owners.isEmpty, "Untrusted capture skips the AX application lookup")
        trusted = true
        suite.expect(confirm([2]) == nil && owners == [42], "Unavailable owner window list leaves geometry undecided")
        windows = [.init(nil), .init(2, "AXStandardWindow")]
        suite.expect(confirm([2]) == nil, "A missing target makes even a standard candidate inconclusive")
        windows = [.init(2, "AXSheet"), .init(1), .init(3, "AXFullScreenWindow"), .init(4),
                   .init(5, "AXSheet"), .init(2, "AXStandardWindow"), .init(nil)]
        suite.expect(confirm([2, 3, 4, 5, 6, 6]) == [4, 5, 6], "Only positive standard and full-screen matches are removed")
        suite.expect(confirm([2, 3]) == [], "Last AX entry wins and a confirmed empty set is distinct from nil")
    }
}

// Only the tap registration and its callback are simulated. Session gating,
// tap reconciliation and teardown come from the production declarations.
final class SessionActivity {
    static let shared = SessionActivity()
    var isActive = true
}
final class Port { var enabled = false }
final class Source { let port: Port; init(_ port: Port) { self.port = port } }
func CFMachPortCreateRunLoopSource(_ allocator: CFAllocator?, _ port: Port, _ order: CFIndex) -> Source {
    Source(port)
}
final class CGEvent {
    static func tapIsEnabled(tap: Port) -> Bool { tap.enabled }
    static func tapEnable(tap: Port, enable: Bool) { tap.enabled = enable }
}
enum MainHandledTap {
    typealias Callback = (CGEventTapProxy?, CGEventType, CGEvent, UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
    static var callback: Callback?
    static var owner: UnsafeMutableRawPointer?
    static var attempts = 0
    static var fail = false
    static var served: Source?
    static func create(tap: CGEventTapLocation, place: CGEventTapPlacement, options: CGEventTapOptions,
                       eventsOfInterest mask: CGEventMask, callback: @escaping Callback,
                       userInfo: UnsafeMutableRawPointer?) -> Port? {
        attempts += 1
        precondition(tap == .cgSessionEventTap && place == .headInsertEventTap && options == .defaultTap)
        precondition(mask == (1 << CGEventType.otherMouseDown.rawValue | 1 << CGEventType.otherMouseUp.rawValue))
        guard !fail else { return nil }
        self.callback = callback
        owner = userInfo
        return Port()
    }
    static func serve(_ source: Source?) { served = source }
    static func retire(_ port: Port?, source: Source?) {
        precondition(source === served && source?.port === port && port?.enabled != true)
        served = nil
        callback = nil
        owner = nil
    }
}

final class RadialMenuService {
    var mouseTap: Port?
    var mouseTapSource: Source?
    var isWatchingMouseButton = false
    var received: [CGEventType] = []
    func mouseTapWanted(profiles: [RadialMenuProfile]?) -> Bool { profiles?.isEmpty != true }
    func handleMouseTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        received.append(type)
        return nil
    }

    func check(_ suite: TestSuite) {
        let session = SessionActivity.shared
        trusted = false
        syncMouseTap()
        trusted = true
        session.isActive = false
        syncMouseTap()
        session.isActive = true
        syncMouseTap(profiles: [])
        suite.expect(MainHandledTap.attempts == 0, "Trust, active session and demand are all required")
        MainHandledTap.fail = true
        syncMouseTap()
        suite.expect(!isWatchingMouseButton && mouseTap == nil && MainHandledTap.served == nil,
                     "Rejected registration publishes no watcher")
        MainHandledTap.fail = false
        syncMouseTap()
        let original = mouseTap
        syncMouseTap()
        suite.expect(isWatchingMouseButton && original?.enabled == true && MainHandledTap.served?.port === original
                     && MainHandledTap.attempts == 2, "A healthy tap stays registered across syncs")
        let event = CGEvent()
        let callback = MainHandledTap.callback!
        suite.expect(callback(nil, .otherMouseDown, event, nil)?.takeUnretainedValue() === event && received.isEmpty,
                     "Missing context passes the event through")
        suite.expect(callback(nil, .otherMouseUp, event, MainHandledTap.owner) == nil && received == [.otherMouseUp],
                     "The owner can consume a release")
        original?.enabled = false
        syncMouseTap()
        suite.expect(mouseTap !== original && mouseTap?.enabled == true && isWatchingMouseButton
                     && MainHandledTap.attempts == 3, "A disabled port is retired and replaced")
        func expectStopped(_ reason: String) {
            suite.expect(mouseTap == nil && MainHandledTap.served == nil && !isWatchingMouseButton,
                         "Losing \(reason) retires the source and port")
        }
        trusted = false
        syncMouseTap()
        expectStopped("Accessibility")
        trusted = true
        syncMouseTap()
        session.isActive = false
        syncMouseTap()
        expectStopped("the active session")
        session.isActive = true
        syncMouseTap()
        syncMouseTap(profiles: [])
        expectStopped("the last trigger")
    }
}

@main enum SelectionRunner {
    @MainActor static func main() throws {
        let suite = TestSuite()
        OrbitSelectionRegressionTests.run(suite)
        Capture.check(suite)
        RadialMenuService().check(suite)
        try Storage().check(suite, directory: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        suite.finish()
    }
}
