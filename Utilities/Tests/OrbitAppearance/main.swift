// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Exercise panel lifetimes, dismissal policy and display selection.

import Combine
import Foundation

// Module-local doubles shadow the system objects in the production files.
// No NSApplication, real displays or preference domains are needed.
struct AppearanceStrings { let system, light, dark: String }
enum DefaultsKey {
    static let appearance = "choice"
    static let liquidGlassEnabled = "window"
    static let notchLiquidGlassEnabled = "island"
}
final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = ["choice": "obsolete", "window": true]
    private(set) var writes: [String] = []
    func string(forKey key: String) -> String? { values[key] as? String }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func set(_ value: Any, forKey key: String) {
        values[key] = value
        writes.append(key)
    }
}

struct NSAppearance {
    enum Name { case aqua, darkAqua }
    let name: Name
    init?(named name: Name) { self.name = name }
}
final class NSPopover {
    var appearance: NSAppearance? { didSet { updates += 1 } }
    private(set) var updates = 0
}
let NSApp = NSPopover()

func checkAppearance() {
    let defaults = UserDefaults.standard
    let controller = AppAppearanceController.shared
    precondition(controller.appearance == .system && controller.liquidGlassEnabled)
    precondition(!controller.notchLiquidGlassEnabled && NSApp.updates == 0)
    var published: [AppAppearance] = []
    let subscription = controller.$appearance.sink { published.append($0) }
    defer { subscription.cancel() }
    controller.appearance = .system
    controller.apply()
    precondition(NSApp.updates == 1 && NSApp.appearance == nil && defaults.writes.isEmpty)
    controller.appearance = .dark
    let first = NSPopover()
    controller.follow(panel: first)
    precondition(first.appearance?.name == .darkAqua && NSApp.appearance?.name == .darkAqua)
    controller.appearance = .dark
    controller.liquidGlassEnabled = true
    controller.notchLiquidGlassEnabled = false
    precondition(defaults.writes == ["choice"] && defaults.string(forKey: "choice") == "dark")
    controller.liquidGlassEnabled = false
    controller.notchLiquidGlassEnabled = true
    precondition(defaults.writes == ["choice", "window", "island"])
    precondition(!defaults.bool(forKey: "window") && defaults.bool(forKey: "island"))
    precondition(NSApp.updates == 2 && first.updates == 1)
    weak var released: NSPopover?
    do {
        let replacement = NSPopover()
        released = replacement
        controller.follow(panel: replacement)
        precondition(replacement.appearance?.name == .darkAqua)
        controller.appearance = .light
        precondition(replacement.appearance?.name == .aqua && NSApp.appearance?.name == .aqua)
        precondition(first.updates == 1)
        controller.appearance = .system
        precondition(replacement.appearance == nil && NSApp.appearance == nil)
    }
    precondition(released == nil)
    controller.appearance = .dark
    precondition(NSApp.appearance?.name == .darkAqua && first.updates == 1)
    precondition(published == [.system, .system, .dark, .dark, .light, .system, .dark])
    precondition(defaults.writes == ["choice", "window", "island", "choice", "choice", "choice"])
}

enum SettingsPage { case general }
enum AirPlayRouteManager { static var isPresentingPicker = false }
final class HomebrewManager {
    static let shared = HomebrewManager()
    struct Status { let isActive: Bool }
    var operationStatus: Status? {
        get { reads += 1; return status }
        set { status = newValue }
    }
    private var status: Status?
    private(set) var reads = 0
}
final class JunkCleaner {
    static let shared = JunkCleaner()
    enum Phase: Equatable { case idle, scanning, results, cleaning, done(freed: Int64, failed: Int) }
    var phase = Phase.idle
}
final class AppUninstaller {
    static let shared = AppUninstaller()
    enum Phase: Equatable { case empty, scanning, results, removing, done(freed: Int64, failed: [String]) }
    var phase = Phase.empty
}
func checkDismissal() {
    let panel = PanelInteractionState.shared
    precondition(!panel.preventsPopoverDismissal && panel.hostedSettingsPage == nil && panel.anchorScreen == nil)
    panel.hostedSettingsPage = .general
    let cleaning: [(JunkCleaner.Phase, Bool)] = [
        (.idle, false), (.scanning, true), (.results, false), (.cleaning, true), (.done(freed: 4, failed: 1), false)
    ]
    let removal: [(AppUninstaller.Phase, Bool)] = [
        (.empty, false), (.scanning, true), (.results, false), (.removing, true), (.done(freed: 4, failed: []), false)
    ]
    for flags in 0..<8 {
        panel.viewKeepsPopoverOpen = flags & 1 != 0
        panel.isPresentingPopoverModal = flags & 2 != 0
        AirPlayRouteManager.isPresentingPicker = flags & 4 != 0
        for active in [nil, false, true] {
            HomebrewManager.shared.operationStatus = active.map(HomebrewManager.Status.init)
            for (phase, busy) in cleaning {
                JunkCleaner.shared.phase = phase
                for (step, removing) in removal {
                    AppUninstaller.shared.phase = step
                    let expected = flags != 0 || active == true || busy || removing
                    let prior = HomebrewManager.shared.reads
                    precondition(panel.preventsPopoverDismissal == expected,
                                 "flags=\(flags) brew=\(String(describing: active)) cleaner=\(phase) uninstall=\(step)")
                    precondition(HomebrewManager.shared.reads == prior + (flags == 0 ? 1 : 0))
                }
            }
        }
    }
}

enum NSEvent { static var mouseLocation = CGPoint.zero }
final class NSScreen {
    static var screens: [NSScreen] = []
    static var main: NSScreen?
    let displayID: UInt32
    let frame: CGRect
    var visibleFrame: CGRect { frame.insetBy(dx: 4, dy: 8) }
    init(_ id: UInt32, _ x: CGFloat) {
        displayID = id
        frame = CGRect(x: x, y: 0, width: 800, height: 600)
    }
}

func checkScreens() {
    let fallback = CGRect(x: 0, y: 0, width: 1440, height: 900)
    precondition(NSScreen.withMenuBar == nil && NSScreen.withMouse == nil)
    precondition(NSScreen.pointerVisibleFrame == fallback && NSScreen.pointerFrame == fallback)
    let left = NSScreen(1, -800)
    let primary = NSScreen(2, 0)
    NSScreen.screens = [left, primary]
    NSScreen.main = left
    precondition(NSScreen.withMenuBar === primary)
    NSEvent.mouseLocation = CGPoint(x: 0, y: 600)
    precondition(NSScreen.pointerFrame == primary.frame && NSScreen.pointerVisibleFrame == primary.visibleFrame)
    NSEvent.mouseLocation = CGPoint(x: 900, y: 400)
    precondition(NSScreen.withMouse === left)
    NSScreen.main = nil
    NSScreen.screens = [NSScreen(1, -800), NSScreen(0, 800)]
    precondition(left.isStillAttached && !primary.isStillAttached && !NSScreen.screens[1].isStillAttached)
    precondition(NSScreen.withMenuBar === NSScreen.screens.first)
    NSEvent.mouseLocation = CGPoint(x: -900, y: 400)
    precondition(NSScreen.withMouse == nil && NSScreen.pointerFrame == left.frame)
    precondition(NSScreen.pointerVisibleFrame == left.visibleFrame)
}

func checkGlass() {
    let available: Bool
    if #available(macOS 26.0, *) { available = true } else { available = false }
    precondition(LiquidGlassSupport.isSupported == available)
    let unavailable = LiquidGlassSupport(windows: true, island: true, supported: false)
    precondition(!unavailable.windows && !unavailable.island)
    let windowOnly = LiquidGlassSupport(windows: true, island: false, supported: true)
    precondition(windowOnly.windows && !windowOnly.island)
    for flags in 0..<8 {
        let result = LiquidGlassSupport.isEnabled(inNotch: flags & 1 != 0, windows: flags & 2 != 0,
                                                  island: flags & 4 != 0)
        precondition(result == (available && [2, 5, 6, 7].contains(flags)))
    }
}

checkAppearance()
checkDismissal()
checkScreens()
checkGlass()
print("Orbit appearance and panel checks passed")
