// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Bounded menu traversal and classified pasteboard types in one pass.
// Modified by YQ Software Solutions on 2026-12-20. Made clipboard routing explicit and paired shortcut suspension with restoration.

import AppKit
import ApplicationServices
import UniformTypeIdentifiers

/// Pastes the clipboard as plain text on a global shortcut: strips fonts,
/// colors and links, pastes, and quietly puts the original rich content back
/// so later normal pastes keep their formatting. Requires Accessibility for
/// the synthesized ⌘V.
final class PastePlainService: ObservableObject {
    static let shared = PastePlainService()

    @Published private(set) var shortcutRegistrationFailed = false

    private let hotkey = QuickToolHotkey(id: 10)

    /// The permission prompt fires at most once per launch, so a shortcut
    /// mashed without Accessibility nags once instead of five times.
    private var promptedForAccessibility = false

    private init() {
        hotkey.onPress = { [weak self] in self?.performPastePlain() }
    }

    func syncWithPreferences() {
        let enabled = AppFeature.pastePlain.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.pastePlainEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.pastePlainShortcut,
                                            fallback: .pastePlainDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.pastePlainShortcut)
    }

    func suspend() {
        hotkey.unregister()
    }

    func performPastePlain() {
        if AXIsProcessTrusted() {
            // Promised data can block until the source application responds.
            GeneralPasteboardAccess.shared.async({
                guard let text = Self.plainText(from: .general), !text.isEmpty else { return nil as String? }
                return text
            }) { [weak self] text in self?.pastePlain(text) }
        } else if promptedForAccessibility {
            NSSound.beep()
        } else {
            promptedForAccessibility = true
            Permissions.shared.requestAccessibility()
        }
    }

    private func pastePlain(_ plain: String?) {
        // The native command preserves insertion style and leaves the original
        // rich payload alone. Only synthetic posts may need a hotkey release.
        if plain != nil && pressNativeMatchStyleItem() { return }
        var restore: (() -> Void)?
        let suspend: () -> Void = { [weak self] in
            guard self?.releaseForStandardPaste() == true else {
                restore = nil
                return
            }
            restore = { [weak self] in self?.syncWithPreferences() }
        }
        let resume: () -> Void = { restore?() }
        let paste = TransientPaste.shared
        switch plain {
        case .none:
            _ = paste.pasteCurrentContents(willPostShortcut: suspend, didPostShortcut: resume)
        case .some(let text):
            _ = paste.paste(text, willPostShortcut: suspend, didPostShortcut: resume)
        }
    }

    /// Lets a synthesized standard paste reach the app in front. When this
    /// shortcut is that same command, its registration takes the paste for a
    /// press of the shortcut. True when the hotkey was released, and the
    /// caller then calls `syncWithPreferences` once the paste has gone out.
    func releaseForStandardPaste() -> Bool {
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.pastePlainShortcut,
                                            fallback: .pastePlainDefault)
        guard shortcut.isStandardPasteCommand else { return false }
        hotkey.unregister()
        return true
    }

    /// Presses the frontmost app's own matching-style paste when its menus
    /// carry the universal ⌥⇧⌘V equivalent. Found by key equivalent, never by
    /// localized title, same as the mouse navigation menu press. Returns
    /// false when the app has no such command (or refuses the press) so the
    /// caller falls back to the synthesized paste.
    /// Bundles known to carry no ⌥⇧⌘V menu item, so their menu bar is not
    /// re-walked on every single press. An app gets another chance after a
    /// relaunch (the pid changes) — menus rarely grow the item mid-run, and
    /// the synthesized fallback covers it if they do.
    private var noMatchStyleItem = Set<pid_t>()

    private func pressNativeMatchStyleItem() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let pid = app.processIdentifier
        guard !noMatchStyleItem.contains(pid) else { return false }
        let application = AXUIElementCreateApplication(pid)
        // A busy target must not hold the main thread for AX's default
        // multi-second timeout; every traversed element gets the same bound.
        AXUIElementSetMessagingTimeout(application, 0.35)
        guard let menuBar: AXUIElement = Self.attribute(kAXMenuBarAttribute, from: application) else {
            return false
        }
        guard let item = Self.findMatchStyleItem(in: menuBar) else {
            noMatchStyleItem.insert(pid)
            if noMatchStyleItem.count > 64 { noMatchStyleItem.removeAll() }
            return false
        }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// Depth 3 is a direct item of a top level menu (bar, bar item, menu,
    /// item), where every app keeps its paste commands; anything deeper is
    /// out of reach on purpose, and the visited cap keeps a pathological
    /// menu bar from stalling the press.
    private static func findMatchStyleItem(in menuBar: AXUIElement) -> AXUIElement? {
        // Keep a cursor per open submenu. Advance in menu order, stopping
        // immediately at the budget even for a wide, malformed menu.
        var path = [[menuBar][...]]
        var budget = 600
        while budget > 0, !path.isEmpty {
            guard let item = path[path.count - 1].popFirst() else {
                path.removeLast()
                continue
            }
            budget -= 1
            AXUIElementSetMessagingTimeout(item, 0.35)
            let key: String? = attribute(kAXMenuItemCmdCharAttribute, from: item)
            let mask: NSNumber? = attribute(kAXMenuItemCmdModifiersAttribute, from: item)
            let enabled: NSNumber? = attribute(kAXEnabledAttribute, from: item)
            if QuickToolsSupport.isMatchStyleEquivalent(commandCharacter: key,
                                                        modifierMask: mask?.uint32Value,
                                                        isEnabled: enabled?.boolValue != false) {
                return item
            }
            if path.count < 4, let children: [AXUIElement] = attribute(kAXChildrenAttribute, from: item) {
                path.append(children[...])
            }
        }
        return nil
    }

    private static func attribute<T>(_ name: String, from element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value as? T
    }

    /// The clipboard's text without any formatting: the plain string when
    /// present, else the text of its RTF or HTML content.
    static func plainText(from pasteboard: NSPasteboard) -> String? {
        // File copies advertise their name or path as text, and reading
        // anything from a promise can make the source render its files.
        let fileTypes: Set<String> = [
            "NSFilenamesPboardType", "NSFileContentsPboardType",
            "com.apple.NSFilePromiseItemMetaData", "Apple files promise pasteboard type",
            "com.apple.pasteboard.promised-file-url",
        ]
        let media: [UTType] = [.image, .movie, .video, .audio, .pdf]
        let rich: [UTType] = [.rtf, .rtfd, .flatRTFD]
        var hasMedia = false
        var hasFormatting = false
        for offered in pasteboard.types ?? [] {
            if fileTypes.contains(offered.rawValue) { return nil }
            guard let type = UTType(offered.rawValue) else { continue }
            if type.conforms(to: .fileURL) { return nil }
            hasMedia = hasMedia || media.contains { type.conforms(to: $0) }
            hasFormatting = hasFormatting || rich.contains { type.conforms(to: $0) }
        }

        // Delay any data request until we have ruled out promised files.
        // Formatted document selections can include a preview alongside
        // genuine text. A lone link accompanying media is a fallback.
        if let plain = pasteboard.string(forType: .string) {
            if hasMedia {
                if plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                if !hasFormatting && QuickToolsSupport.isMediaTextFallback(plain) { return nil }
            }
            return plain
        }
        guard !hasMedia else { return nil }
        if let rtf = pasteboard.data(forType: .rtf),
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return attributed.string
        }
        if let html = pasteboard.data(forType: .html),
           let attributed = NSAttributedString(html: html, documentAttributes: nil) {
            return attributed.string
        }
        return nil
    }
}
