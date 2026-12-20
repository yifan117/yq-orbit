// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

enum DefaultsKey {
    static let commandBarEmojiShortcut = "emoji"
    static let commandBarEmojiApprovedShortcut = "approved"
    static let systemShortcutTakeOverKeys = "keys"
}

enum ShortcutClearingTests {
    final class UserDefaults {
        static let standard = UserDefaults()
        var values = [String: Any]()
        func set(_ value: Any?, forKey key: String) { values[key] = value }
        func string(forKey key: String) -> String? { values[key] as? String }
    }

    enum SystemShortcutTakeover {
        static let lock = NSLock()
        // A stale blanket entry must never count as emoji approval.
        static var takeOverKeys: Set<String> = ["emoji"]
        static var refreshed = [String]()
        static func refresh(_ key: String) {
            precondition(lock.try(), "refresh must be outside the preference lock")
            lock.unlock()
            refreshed.append(key)
        }
        // AGREEMENT
    }

    static func check(_ suite: TestSuite) {
        typealias Policy = SystemShortcutTakeover
        Policy.setTakeOver("z", true)
        Policy.setTakeOver("a", true)
        Policy.setTakeOver("z", true)
        suite.expect(Policy.isTakenOver("z", for: .commandBarEmojiDefault) && Policy.isTakenOver("a")
                     && UserDefaults.standard.values["keys"] as? [String] == ["a", "emoji", "z"],
                     "ordinary approvals persist by feature in sorted order without duplicates")
        Policy.setTakeOver("a", false)
        suite.expect(!Policy.isTakenOver("a") && Policy.isTakenOver("z")
                     && UserDefaults.standard.values["keys"] as? [String] == ["emoji", "z"],
                     "revocation leaves unrelated preferences intact")
        OrbitHotkeysRegressionTests.run(suite)
        suite.expect(Policy.takeOverKeys == ["emoji", "z"]
                     && Policy.refreshed == ["z", "a", "z", "a"] + Array(repeating: "emoji", count: 5),
                     "all decisions refresh their own claims and emoji never edits feature approvals")
    }
}

enum Input {
    final class CGEvent {
        var code = SuperKeySupport.triggerKeyCode
        var flags: CGEventFlags = [.maskShift]
        var repeats: Int64 = 1
        var reads = [CGEventField]()
        func getIntegerValueField(_ field: CGEventField) -> Int64 {
            reads.append(field)
            return field == .keyboardEventKeycode ? code : repeats
        }
    }
    enum EventTimestamp { static func nanoseconds(of event: CGEvent) -> UInt64 { 99 } }
    static let mouseDownTypes: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    // CLASSIFIER

    static func check(_ suite: TestSuite) {
        let event = CGEvent()
        func input(_ type: CGEventType) -> SuperKeySupport.Event {
            classify(type: type, source: .rightOption, event: event)
        }
        suite.expect(mouseDownTypes.allSatisfy { input($0) == .otherKey } && event.reads.isEmpty,
                     "mouse presses never read keyboard fields")
        suite.expect(input(.flagsChanged) == .otherModifier && input(.keyUp) == .triggerUp(timestamp: 99)
                     && !event.reads.contains(.keyboardEventAutorepeat),
                     "modifier changes take precedence and release skips repeat data")
        suite.expect(input(.keyDown) == .triggerDown(isRepeat: true, hasPrimaryModifiers: true, timestamp: 99),
                     "a repeated trigger carries the timestamp and shift")
        event.flags = [.maskAlphaShift]
        event.repeats = 0
        suite.expect(input(.keyDown) == .triggerDown(isRepeat: false, hasPrimaryModifiers: false, timestamp: 99),
                     "Caps Lock alone does not cancel a solo tap")
        event.code = SuperKeySource.rightOption.keyCode
        suite.expect(input(.flagsChanged) == .sourceKey && input(.keyDown) == .otherKey,
                     "the configured raw key matters only on modifier changes")
        event.code = SuperKeySource.capsLock.keyCode
        suite.expect(input(.flagsChanged) == .otherModifier, "the previous source no longer requests mapping repair")
    }
}

let suite = TestSuite()
Input.check(suite)
ShortcutClearingTests.check(suite)
suite.finish()
