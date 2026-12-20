// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Isolate Finder palette lookup, action selection and insertion confirmation.

import AppKit
import ApplicationServices

enum FinderNewFileToolbarRecovery {
    /// Finder owns its toolbar. Use its own customization palette when
    /// Accessibility is already granted, otherwise leave the Finder open for
    /// the steps shown in settings.
    static func restore(completion: @escaping (Bool) -> Void) {
        let workspace = NSWorkspace.shared
        func finish(_ restored: Bool, showFolder: Bool = false) {
            DispatchQueue.main.async {
                if showFolder { workspace.open(FileManager.default.homeDirectoryForCurrentUser) }
                completion(restored)
            }
        }

        guard let finderURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.finder")
        else { return finish(false) }
        let title = FeatureStrings.finderNewFile(L10n.shared.language).title
        workspace.openApplication(at: finderURL, configuration: .init()) { finder, _ in
            guard let finder, AXIsProcessTrusted() else { return finish(false, showFolder: true) }
            DispatchQueue.global(qos: .userInitiated).async {
                guard FinderNewFileService.extensionEnabled else { return finish(false) }
                finish(restore(in: finder, title: title))
            }
        }
    }

    private static func restore(in finder: NSRunningApplication, title: String) -> Bool {
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Reopening the Finder normally brings up its browser window. Open a
        // folder if it still has none (for example, just the Desktop is visible).
        if focusedWindow(of: app) == nil {
            DispatchQueue.main.sync { _ = NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
        }
        guard let window = waitFor({ focusedWindow(of: app) }), sheet(in: window) == nil else { return false }
        let kit = Bundle(for: NSToolbar.self)
        let customize = kit.localizedString(forKey: "Customize Toolbar\\U2026", value: "Customize Toolbar…", table: "Toolbar")
        guard let command = uniqueMatch(in: CommandBarMenus.items(for: finder.processIdentifier),
                                        where: { $0.title == customize }),
              finder.isActive, CommandBarMenus.press(command) else { return false }
        guard let sheet = waitFor({ focusedWindow(of: app).flatMap { sheet(in: $0) } }),
              finder.isActive else { return false }

        let format = kit.localizedString(forKey: "%@ toolbar item", value: "%@ toolbar item", table: "Accessibility")
        let label = String(format: format, title)
        let elements = descendants(of: sheet)
        guard let item = paletteItem(label, in: elements) else { return false }
        if !isInstalled(item) {
            let insert = kit.localizedString(forKey: "Insert at beginning of toolbar", value: nil, table: "Accessibility")
            guard let action = action(named: insert, on: item), finder.isActive,
                  AXUIElementPerformAction(item, action as CFString) == .success else { return false }
            // AppKit may disable the old object or replace it with a disabled copy.
            let installed = waitFor {
                if isInstalled(item) { return item }
                guard let newItem = paletteItem(label, in: descendants(of: sheet)), isInstalled(newItem) else {
                    return nil
                }
                return newItem
            }
            guard installed != nil else { return false }
        }

        let done = kit.localizedString(forKey: "Done", value: nil, table: "Toolbar")
        let button = elements.first { element in
            value(element, kAXRoleAttribute) as? String == kAXButtonRole &&
                value(element, kAXTitleAttribute) as? String == done
        }
        if let button, finder.isActive { AXUIElementPerformAction(button, kAXPressAction as CFString) }
        return true
    }

    static func uniqueMatch<Element>(in entries: [Element], where matches: (Element) -> Bool) -> Element? {
        var result: Element?
        for entry in entries where matches(entry) {
            guard result == nil else { return nil }
            result = entry
        }
        return result
    }

    private static func paletteItem(_ label: String, in elements: [AXUIElement]) -> AXUIElement? {
        uniqueMatch(in: elements) { element in
            guard value(element, kAXRoleAttribute) as? String == kAXImageRole else { return false }
            return [kAXDescriptionAttribute, kAXTitleAttribute].contains { key in
                value(element, key) as? String == label
            }
        }
    }

    private static func isInstalled(_ item: AXUIElement) -> Bool {
        value(item, kAXEnabledAttribute) as? Bool == false
    }

    private static func action(named label: String, on item: AXUIElement) -> String? {
        var names: CFArray?
        guard AXUIElementCopyActionNames(item, &names) == .success,
              let actions = names as? [String] else { return nil }
        for name in actions {
            if name == label { return name }
            var description: CFString?
            if AXUIElementCopyActionDescription(item, name as CFString, &description) == .success,
               description as String? == label { return name }
        }
        return nil
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        guard let window = value(app, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func sheet(in window: AXUIElement) -> AXUIElement? {
        if value(window, kAXRoleAttribute) as? String == kAXSheetRole { return window }
        return children(of: window).first { value($0, kAXRoleAttribute) as? String == kAXSheetRole }
    }

    private static func descendants(of sheet: AXUIElement) -> [AXUIElement] {
        boundedDescendants(of: sheet, children: children)
    }

    // Keep Finder's order within each level. A partial traversal cannot
    // establish uniqueness, so reject the entire palette at the limit.
    static func boundedDescendants<Node>(of root: Node, children: (Node) -> [Node]) -> [Node] {
        var level = [root]
        var visited = [Node]()
        while !level.isEmpty {
            var next = [Node]()
            for parent in level {
                let batch = children(parent)
                guard batch.count < 256 - visited.count - next.count else { return [] }
                next.append(contentsOf: batch)
            }
            visited.append(contentsOf: next)
            level = next
        }
        return visited
    }

    /// Window activation and the customization sheet finish asynchronously in Finder.
    private static func waitFor(_ read: () -> AXUIElement?) -> AXUIElement? {
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        repeat {
            if let element = read() { return element }
            Thread.sleep(forTimeInterval: 0.08)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return nil
    }
}
