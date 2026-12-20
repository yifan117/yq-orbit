// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

enum OrbitHotkeysRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Takeover = ShortcutClearingTests.SystemShortcutTakeover
        let emoji = DefaultsKey.commandBarEmojiShortcut
        let key = DefaultsKey.commandBarEmojiApprovedShortcut
        let defaults = ShortcutClearingTests.UserDefaults.standard
        let previous = defaults.string(forKey: key)
        defer { defaults.set(previous, forKey: key) }

        let accepted = GlobalShortcut.commandBarEmojiDefault
        let changed = GlobalShortcut(keyCode: accepted.keyCode, modifiers: [.command, .shift])
        Takeover.setTakeOver(emoji, true, shortcut: accepted)
        suite.expect(defaults.string(forKey: key) == accepted.storageValue
                     && Takeover.isTakenOver(emoji, for: accepted)
                     && !Takeover.isTakenOver(emoji, for: changed)
                     && !Takeover.isTakenOver(emoji), "emoji approval requires the exact recorded combination")
        Takeover.setTakeOver(emoji, true, shortcut: changed)
        suite.expect(!Takeover.isTakenOver(emoji, for: accepted) && Takeover.isTakenOver(emoji, for: changed),
                     "a replacement supersedes the old approval")
        Takeover.setTakeOver(emoji, false, shortcut: changed)
        suite.expect((defaults.string(forKey: key) ?? "").isEmpty && !Takeover.isTakenOver(emoji, for: changed),
                     "opting out removes the approved combination")
        Takeover.setTakeOver(emoji, true, shortcut: accepted)
        Takeover.setTakeOver(emoji, true)
        suite.expect(!Takeover.isTakenOver(emoji, for: accepted) && !Takeover.isTakenOver(emoji),
                     "an empty offer cannot preserve approval or grant a blanket takeover")
    }
}
