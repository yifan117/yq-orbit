// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Combine
import Foundation

/// Apps that temporarily turn off every Window Layout input while focused.
final class WindowLayoutIgnoredApps: ObservableObject {
    static let shared = WindowLayoutIgnoredApps()

    @Published private(set) var apps: [String] = []

    private init() {
        reload()
    }

    func reload() {
        let raw = UserDefaults.standard.stringArray(forKey: DefaultsKey.windowLayoutIgnoredApps) ?? []
        let canonical = Defaults.sanitizedBundleIdentifierList(raw)
        if canonical != raw { store(canonical) }
        apps = canonical
    }

    func add(_ bundleID: String) {
        let candidate = Defaults.sanitizedBundleIdentifierList([bundleID])
        guard let id = candidate.first, !apps.contains(id) else { return }
        let next = apps + [id]
        store(next)
        apps = next
    }

    func remove(_ bundleID: String) {
        guard let index = apps.firstIndex(of: bundleID) else { return }
        var next = apps
        next.remove(at: index)
        store(next)
        reload()
    }

    private func store(_ identifiers: [String]) {
        UserDefaults.standard.set(identifiers, forKey: DefaultsKey.windowLayoutIgnoredApps)
    }

    func contains(bundleID: String?, executablePath: @autoclosure () -> String?) -> Bool {
        Self.matches(bundleID: bundleID, executablePath: executablePath(), apps: apps)
    }

    /// A program listed by its path is matched by that path even when it
    /// reports a bundle identifier, as a JVM does once AWT registers it
    /// (issue #1009). The path is read only while the list names one.
    static func matches(bundleID: String?, executablePath: @autoclosure () -> String?, apps: [String]) -> Bool {
        MouseAppExceptionSupport.identities(
            bundleID: bundleID,
            executablePath: executablePath(),
            readsPath: apps.contains(where: MouseAppExceptionSupport.isExecutablePathIdentity))
            .contains(where: apps.contains)
    }
}
