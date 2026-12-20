import AppKit

@main @MainActor
struct DiscoverBarTests {
    static func main() {
        let suite = "Orbit.DiscoverBarTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([String](), forKey: "apps")
        let layout = ["sound": "Overflow", "clock": "Bar", "controlCenter": "Bar"]
        defaults.set(layout, forKey: "placements")
        let model = Shortcuts(defaults: defaults, trusted: { false })
        model.openPrivacy = { _ in fatalError("Unexpected privacy request") }

        let entry = DiscoverBuiltIn.bar
        precondition(entry.id == "bar" && entry.title == "Menu bar")
        precondition(entry.alternative == "Bartender")
        precondition(NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil) != nil)
        precondition(entry.summary == "Put less-used items in Overflow.")
        precondition(entry.details.contains("Locked items stay in place."))
        precondition(entry.details.contains("Some changes need Accessibility."))
        precondition(entry.enableHint == "Enable adds a shortcut to the editor. Your current menu bar layout stays in place.")
        precondition(entry.keywords.contains("menu bar organisation"))
        precondition(entry.sourcePath == "Sources/Orbit/Shortcuts.swift")
        precondition(FileManager.default.fileExists(atPath: entry.sourcePath))

        let host = EditorHost()
        host.drawerEvent(.enterCaret)
        let stalePreview = host.interaction.pending!
        host.editFromNotch()
        host.interaction.fire(stalePreview, pointer: .caret)
        precondition(host.anchoredToNotch && host.interaction.mode == .editor)
        host.editFromNotch()
        precondition(host.interaction.mode == .editor)
        host.drawerEvent(.done)
        precondition(host.interaction.mode == .pinned)
        host.drawerEvent(.dismiss)
        precondition(!host.interaction.isOpen)

        // On a relaunch without access, discovery will not refresh the locks.
        model.syncEnabled = true
        model.discoverMenuBarApps()
        precondition(!model.accessGranted && !model.accessAttempted)
        precondition(model.journal.placements == layout && model.journal.pending.isEmpty)
        let locked: Set<String> = ["clock", "controlCenter"]
        precondition(model.unavailableItems == locked, "Restored extras must be locked before discovery")
        for item in model.items where locked.contains(item.id) { model.place(item, .overflow) }
        precondition(model.journal.pending.isEmpty)

        let sound = model.items.first { $0.id == "sound" }!
        model.place(sound, .bar)
        precondition(model.journal.pending == ["sound": "Bar"])
        let restored = Shortcuts(defaults: defaults, trusted: { false })
        precondition(restored.overflow == [sound] && restored.journal.requested("sound") == .bar)

        // syncEnabled is false on this model, so moves commit locally only.
        restored.movePinsToOverflow()
        precondition(Set(restored.pinned.map(\.id)) == locked)
        precondition(!restored.canMove(to: .overflow))
        let extras = Shortcut.menuExtras.map(\.item)
        restored.mergeMenuBarApps(extras + extras)
        precondition(restored.unavailableItems == locked)
        restored.movePinsToOverflow()
        let reopened = Shortcuts(defaults: defaults, trusted: { false })
        precondition(Set(reopened.pinned.map(\.id)) == locked)
        precondition(reopened.overflow.count == Shortcut.system.count + 2)
        precondition(reopened.journal.pending.isEmpty)
        reopened.clearDrawer()
        let cleared = Shortcuts(defaults: defaults, trusted: { false })
        precondition(cleared.overflow.isEmpty && !cleared.canMove(to: .bar))
        precondition(cleared.pinned.count == Shortcut.system.count + extras.count)
        print("PASS Menu bar entry, editor navigation, restored locks, pending moves, Overflow and relaunch")
    }
}
