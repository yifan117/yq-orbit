// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate persistent Dock recovery from live hold ownership.

import Darwin
import Foundation

/// A temporary, opt-in change to the Dock preference, owned by one hover session.
/// CoreDock has no public equivalent. Resolve it at runtime so its removal does
/// not prevent the app (or the normal Dock preview) from working.
final class DockAutohideHold {
    private let defaults: UserDefaults
    private let readAutohide: () -> Bool?
    private let writeAutohide: (Bool) -> Bool
    private(set) var isHolding = false

    static var isSupported: Bool { CoreDock.get != nil && CoreDock.set != nil }

    init(defaults: UserDefaults = .standard,
         readAutohide: @escaping () -> Bool? = { CoreDock.read() },
         writeAutohide: @escaping (Bool) -> Bool = { CoreDock.write($0) }) {
        self.defaults = defaults
        self.readAutohide = readAutohide
        self.writeAutohide = writeAutohide
        // Recover even if the experimental toggle was disabled after a crash.
        end()
    }

    /// Keep the crash marker independent of in-process ownership. A failed
    /// release leaves work for the next end() or application launch.
    private var needsRestore: Bool {
        get { defaults.bool(forKey: DefaultsKey.dockPreviewRestoreAutohide) }
        set {
            let key = DefaultsKey.dockPreviewRestoreAutohide
            if newValue {
                defaults.set(true, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            defaults.synchronize()
        }
    }

    @discardableResult
    func begin() -> Bool {
        guard !isHolding else { return true }
        guard !needsRestore, readAutohide() == true else { return false }
        needsRestore = true
        // A rejected write may still have changed the Dock. Roll it back
        // using the same recovery path as an interrupted session.
        isHolding = writeAutohide(false)
        if !isHolding { end() }
        return isHolding
    }

    func end() {
        isHolding = false
        if needsRestore && writeAutohide(true) {
            needsRestore = false
        }
    }
}

private enum CoreDock {
    typealias Getter = @convention(c) () -> UInt8
    typealias Setter = @convention(c) (UInt8) -> Void
    // Retain the handle for the lifetime of the function pointers.
    static let handle = dlopen(
        "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
        RTLD_LAZY | RTLD_LOCAL)
    static let get: Getter? = symbol("CoreDockGetAutoHideEnabled", as: Getter.self)
    static let set: Setter? = symbol("CoreDockSetAutoHideEnabled", as: Setter.self)

    static func read() -> Bool? { get.map { $0() != 0 } }

    static func write(_ enabled: Bool) -> Bool {
        guard let set, get != nil else { return false }
        set(enabled ? 1 : 0)
        return read() == enabled
    }

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let address = dlsym(handle, name) else { return nil }
        return unsafeBitCast(address, to: type)
    }
}
