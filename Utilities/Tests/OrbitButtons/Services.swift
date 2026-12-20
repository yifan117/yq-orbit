// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import ApplicationServices
import Foundation

struct Focus {
    final class AXUIElement {
        let id: CGWindowID
        var parent: AXUIElement?
        var modal = false
        var timeout: Float = 0
        init(_ id: CGWindowID) { self.id = id }
    }
    enum AXWindowResolver {
        static func windowID(for window: AXUIElement) -> CGWindowID { window.id }
    }
    func elementAttribute(_ window: AXUIElement, _ name: String) -> AXUIElement? {
        precondition(name == (window.id == 0 ? kAXFocusedWindowAttribute : kAXParentAttribute))
        return window.parent
    }
    func stringAttribute(_ window: AXUIElement, _ name: String) -> String? {
        precondition(window.timeout == 0.25 && name == kAXRoleAttribute)
        return window.id <= 5 ? kAXSheetRole : kAXWindowRole
    }
    func AXUIElementSetMessagingTimeout(_ window: AXUIElement, _ timeout: Float) { window.timeout = timeout }
    func AXUIElementCopyAttributeValue(_ window: AXUIElement, _ key: CFString, _ result: inout CFTypeRef?) -> AXError {
        precondition(key as String == kAXModalAttribute)
        result = window.modal as NSNumber
        return .success
    }
    // Insert focus

    func check(_ suite: TestSuite) {
        let nodes = (0...6).map { AXUIElement(CGWindowID($0)) }
        func blocks(_ id: CGWindowID) -> Bool { focusedWindowBlocks(id, in: nodes[0]) }
        suite.expect(!blocks(1), "missing focus cannot block")
        nodes[0].parent = nodes[1]
        nodes[1].modal = true
        suite.expect(!blocks(2), "missing sheet parent fails open")
        for index in 1...5 { nodes[index].parent = nodes[index + 1] }
        suite.expect(blocks(5) && !blocks(6) && nodes[5].timeout == 0.25 && nodes[6].timeout == 0,
                     "the fourth parent is reachable and a fifth is never queried")
        nodes[5].modal = true
        suite.expect(blocks(99), "the last parent still contributes modal state")
        nodes[1].parent = nodes[6]
        suite.expect(!blocks(99), "an unrelated modeless owner allows focus")
        nodes[6].modal = true
        suite.expect(blocks(99), "an app-modal owner blocks every target")
    }
}

enum Cleanup {
    enum Bundle {
        static let main = BundleMock()
        final class BundleMock { var executableURL: URL? }
    }
    final class FileHandle {
        static let nullDevice = FileHandle()
        var closed = false
        func close() throws { closed = true }
    }
    class Pipe { let fileHandleForWriting = FileHandle() }
    final class Process {
        static var last: Process?, fail = true
        var executableURL: URL?, arguments: [String]?, standardInput: Pipe?
        var standardOutput: FileHandle?, standardError: FileHandle?
        var terminationHandler: ((Process) -> Void)?
        func run() throws {
            Self.last = self
            if Self.fail { throw CocoaError(.fileNoSuchFile) }
        }
    }
    final class Handle {
        static let cleanupArgument = "--cleanup"
        let process: Process, input: FileHandle, finished: DispatchSemaphore
        // Insert guard
    }
    static func check(_ suite: TestSuite) {
        suite.expect(Handle() == nil && Process.last == nil, "missing executable prevents launch")
        let path = "/Example Name/'$1'"
        Bundle.main.executableURL = URL(fileURLWithPath: path)
        suite.expect(Handle() == nil && Process.last?.standardInput?.fileHandleForWriting.closed == true,
                     "failed launch closes the waiting pipe")
        Process.fail = false
        guard let handle = Handle() else { return suite.expect(false, "expected a cleanup handle") }
        let child = handle.process
        suite.expect(child.arguments == ["-c", "IFS= read -r _; exec \"$1\" \"$2\"", "sh", path, "--cleanup"]
                     && child.executableURL?.path == "/bin/sh" && child.standardInput?.fileHandleForWriting === handle.input
                     && !handle.input.closed && child.standardOutput === FileHandle.nullDevice
                     && child.standardError === FileHandle.nullDevice, "arguments stay separate and the writer stays open")
        child.terminationHandler?(child)
        suite.expect(handle.finished.wait(timeout: .now()) == .success, "termination signals the owning handle")
    }
}

final class Trackpad {
    struct RadialMenuProfile { let id: Int, trackpadTap: Bool }
    enum AppFeature { case radialMenu
        var isAvailable: Bool { true }
    }
    enum DefaultsKey { case radialMenuEnabled, radialMenuProfiles }
    final class UserDefaults {
        static let standard = UserDefaults()
        var enabled = true
        func bool(forKey: DefaultsKey) -> Bool { enabled }
        func data(forKey: DefaultsKey) -> Data? { precondition(enabled); return nil }
    }
    enum RadialMenuSupport {
        static var profiles = [RadialMenuProfile]()
        static func decodeProfiles(_ data: Data?, defaults: UserDefaults) -> [RadialMenuProfile] { profiles }
    }
    var activeProfile: RadialMenuProfile?
    var sessionActive: Bool { activeProfile != nil }
    var actions = [Int]()
    func endSession() { actions.append(-1); activeProfile = nil }
    func beginSession(for profile: RadialMenuProfile, hold: Bool) {
        precondition(!hold)
        actions.append(profile.id)
        activeProfile = profile
    }
    // Insert toggle
    func check(_ suite: TestSuite) {
        activeProfile = .init(id: 1, trackpadTap: false)
        toggleFromTrackpad()
        RadialMenuSupport.profiles = [activeProfile!, .init(id: 2, trackpadTap: true), .init(id: 3, trackpadTap: true)]
        UserDefaults.standard.enabled = false
        toggleFromTrackpad()
        suite.expect(actions.isEmpty, "disabled and unassigned gestures leave an open menu alone")
        UserDefaults.standard.enabled = true
        toggleFromTrackpad()
        toggleFromTrackpad()
        toggleFromTrackpad()
        suite.expect(actions == [-1, 2, -1, 2], "switch, dismiss and reopen the first opted-in wheel")
    }
}

func checkRelay(_ suite: TestSuite) {
    weak var link: MainHandledTap.Link?
    let port = MainHandledTap.create(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: 0,
        callback: { _, _, _, _ in nil }, userInfo: nil,
        makePort: { _, _, _, _, _, context in
            link = Unmanaged<MainHandledTap.Link>.fromOpaque(context!).takeUnretainedValue()
            return CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)
        })
    guard let port, link != nil else { return suite.expect(false, "private port creation failed") }
    MainHandledTap.retire(port, source: nil)
    MainHandledTap.retire(port, source: nil)
    MainHandledTap.settle()
    suite.expect(link == nil && !CFMachPortIsValid(port), "duplicate port-only retirement releases one callback")
}

let suite = TestSuite()
Focus().check(suite)
Cleanup.check(suite)
Trackpad().check(suite)
Buttons().check(suite)
Navigation.Sender().check(suite)
MainActor.assumeIsolated {
    Capture.check(suite)
    Chip.check(suite)
    Payload.check(suite)
}
checkRelay(suite)
RadialFilePickerTests.run(suite)
NowPlayingOpenContract.run(suite)
OrbitButtonsRegressionTests.run(suite)
suite.finish()
