// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit

enum Defaults {
    static let finderBundleIdentifier = "com.apple.finder"
    static let mandatoryAutoQuitExceptionBundleIDs = [finderBundleIdentifier]
    static func sanitizedBundleIdentifierList(_ values: [String]) -> [String] { values }
}

@main
enum CaptureFixtures {
    struct GlobalShortcut: Equatable {
        let carbonKeyCode: UInt32
        let carbonModifiers: UInt32
    }

    enum SystemShortcutTakeover {
        static var claims = [String: GlobalShortcut]()
        static func claim(_ key: String, shortcut: GlobalShortcut) { claims[key] = shortcut }
        static func release(_ key: String) { claims.removeValue(forKey: key) }
    }

    struct QuickTogglesService {
        static let shared = Self()
        let quitAllExceptions = ["kept"]
    }

    static func main() {
        let hotkey = QuickToolHotkey(id: 310)
        let a = GlobalShortcut(carbonKeyCode: 1, carbonModifiers: 2)
        let b = GlobalShortcut(carbonKeyCode: 2, carbonModifiers: 2)
        precondition(hotkey.sync(enabled: true, shortcut: a, storageKey: "A"))
        precondition(hotkey.sync(enabled: true, shortcut: a, storageKey: "A"))
        precondition(registrationAttempts == 1 && isRegistered(a))
        refuseRegistration = true
        precondition(!hotkey.sync(enabled: true, shortcut: b, storageKey: "B"))
        precondition(!hotkey.isRegistered && registrations.isEmpty && SystemShortcutTakeover.claims.isEmpty)
        refuseRegistration = false
        precondition(hotkey.sync(enabled: true, shortcut: b, storageKey: "B"))
        precondition(SystemShortcutTakeover.claims == ["B": b])
        QuickToolHotkey.unregisterAll()
        precondition(registrations.isEmpty && SystemShortcutTakeover.claims.isEmpty)

        let model = QuitAppsModel(scope: .allExceptFront, frontmostPID: 42)
        let front = NSRunningApplication(42, "Z")
        let other = NSRunningApplication(43, "A")
        let kept = NSRunningApplication(44, "kept")
        NSWorkspace.shared.runningApplications = [other, kept, front]
        model.reload()
        precondition(model.rows.map(\.pid) == [42, 43, 44] && model.restingButton == .allExceptFront)
        model.quitting = [42, 43]
        model.focus = .row(42)
        front.isTerminated = true
        model.reload()
        precondition(model.focus == .row(43) && model.quitting == [43])
        precondition(model.restingButton == .cancel)
        model.frontmostPID = 44
        model.reload()
        precondition(model.restingButton == .all && !model.buttons.contains(.allExceptFront))
        print("Capture hotkey and Quit apps checks passed")
    }
}
