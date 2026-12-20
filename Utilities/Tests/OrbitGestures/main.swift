// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 20 December 2026.

import Foundation

enum MouseExceptionScope: String, CaseIterable {
    case navigation, middleClick
    var defaultsKey: String { rawValue }
}

final class Exceptions {
    // Keep the production reload path without opening the user's defaults domain.
    final class UserDefaults {
        static let standard = UserDefaults()
        var values: [String: [String]] = [:]
        var writes: [String] = []
        func stringArray(forKey key: String) -> [String]? { values[key] }
        func set(_ value: [String], forKey key: String) {
            writes.append(key)
            values[key] = value
        }
    }

    let lock = NSLock()
    var lists: [MouseExceptionScope: [String]] = [:]
    var lookups: [MouseExceptionScope: Set<String>] = [:]
    var allEmpty = true
    var listsNamePath = false
    var updates: [String] = []

    func invalidateCache() { updates.append("invalidate") }
    func refreshSourceTracking() { updates.append("refresh") }
}

let suite = TestSuite()
let defaults = Exceptions.UserDefaults.standard
let exceptions = Exceptions()
let path = "/fixture/bin/tool "
defaults.values = ["navigation": [" app.editor ", "", "app.editor", "app.viewer"],
                   "middleClick": [path]]
exceptions.reload()
suite.expect(defaults.writes == ["navigation"] && defaults.values["navigation"] == ["app.editor", "app.viewer"],
             "reload repairs only malformed lists, preserving the first occurrence")
suite.expect(exceptions.lists[.navigation] == ["app.editor", "app.viewer"]
             && exceptions.lookups[.navigation] == ["app.editor", "app.viewer"]
             && exceptions.lookups[.middleClick] == [path],
             "each tap receives only its own identities, including trailing spaces in paths")
suite.expect(!exceptions.allEmpty && exceptions.listsNamePath, "a path in any scope enables path lookup")

defaults.values["middleClick"] = nil
exceptions.reload()
suite.expect(!exceptions.allEmpty && !exceptions.listsNamePath && exceptions.lookups[.middleClick] == [],
             "removing the last path leaves bundle exceptions active")
defaults.values.removeAll()
exceptions.reload()
suite.expect(exceptions.allEmpty && !exceptions.listsNamePath && exceptions.lookups.values.allSatisfy(\.isEmpty),
             "removing all preferences clears stale tap entries and restores the empty fast path")
suite.expect(defaults.writes == ["navigation"], "missing and canonical values need no repairs")
suite.expect(exceptions.updates == Array(repeating: ["invalidate", "refresh"], count: 3).flatMap { $0 },
             "each reload invalidates the hit cache before rebuilding source tracking")
suite.finish()
