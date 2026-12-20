// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separated editor commands, tab persistence and panel event handling.

import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

/// A floating pad for short-lived text: meeting notes, numbers, fragments on
/// their way somewhere else. Summoned from the panel, the quick panel or a
/// global shortcut, it saves every edit by itself in a small tabbed document, so
/// nothing runs at rest and edits remain available between openings. It steps
/// aside on a click outside, and an option keeps it floating over other apps
/// instead.
final class ScratchpadService: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = ScratchpadService()

    @Published private(set) var shortcutRegistrationFailed = false
    @Published private(set) var isPinned = false
    @Published private(set) var isPreviewing = false
    /// Not a preference: the row is a thing you reach for while writing, not a
    /// choice about the pad, so every opening starts without it and one click
    /// brings it back. Held here rather than in either view so both pads agree
    /// while the pad is up.
    @Published private(set) var marksExpanded = false
    @Published private(set) var pads: [ScratchpadPad] = []
    @Published private(set) var selectedPadID: UUID?
    /// Both pads show this in place until a write succeeds again.
    @Published private(set) var saveFailed = false
    /// Bumped when Command-W asks the view to close the selected tab
    /// (so confirmation stays in SwiftUI).
    @Published private(set) var keyboardCloseSelectedPadSerial = 0
    @Published var text = "" {
        didSet {
            guard hasLoaded, !isReplacingText, var document else { return }
            document.updateSelectedText(text, modifiedAt: Date())
            self.document = document
            pads = document.pads
            scheduleSave()
        }
    }

    private let hotkey = QuickToolHotkey(id: 18)
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private let clicks = QuickPanelClicks()
    private weak var textView: NSTextView?
    private var pendingSave: DispatchWorkItem?
    private var document: ScratchpadDocument?
    private var store = ScratchpadStore(directoryURL: PrivateFileStore.containerURL,
                                        defaults: .standard)
    private var hasLoaded = false
    private var isReplacingText = false
    private(set) var modalInteractionActive = false

    private override init() {
        super.init()
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    func syncWithPreferences() {
        let available = AppFeature.scratchpad.isAvailable
        let enabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.scratchpadShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.scratchpadShortcut,
                                            fallback: .scratchpadDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.scratchpadShortcut)
        if !available {
            hide()
            // Uninstalled in the hub: nothing stays resident.
            panel = nil
        }
    }

    func suspend() {
        hotkey.unregister()
        hide()
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    /// The shortcut is a strict toggle only while the pad has the keyboard:
    /// visible but unfocused, it grabs focus instead of closing, so one press
    /// always lands the caret in the text.
    func toggle() {
        guard !modalInteractionActive else { return }
        if NotchService.shared.showScratchpad(toggle: true) {
            if isVisible { hide() }
            return
        }
        if isVisible, panel?.isKeyWindow == true {
            hide()
        } else {
            show()
        }
    }

    /// The island's own open action passes false: it moves the document out
    /// to the floating pad instead of routing it back into the island.
    func show(allowsIsland: Bool = true) {
        guard AppFeature.scratchpad.isAvailable, !modalInteractionActive else { return }
        if allowsIsland, NotchService.shared.showScratchpad() {
            if isVisible { hide() }
            return
        }
        if isVisible {
            focusText(requiresKeyWindow: false)
            return
        }
        isPreviewing = false
        marksExpanded = false
        isPinned = !closesOnClickOutside
        guard loadApplyingRetention() else {
            let strings = FeatureStrings.scratchpad(L10n.shared.language)
            QuickToolHUD.show(icon: "exclamationmark.triangle", message: strings.loadFailed)
            return
        }
        presentFloatingPad()
    }

    private func presentFloatingPad() {
        let window = ensurePanel()
        installMonitors(for: window)
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) }
        if !onScreen { center(window) }
        window.alphaValue = 0
        window.orderFrontRegardless()
        focusText(requiresKeyWindow: false)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            window.animator().alphaValue = 1
        }
    }

    /// The island edits the same document in place: load it (or the current
    /// copy) without showing the floating pad, and commit when it leaves.
    func loadForEmbedding() -> Bool {
        guard AppFeature.scratchpad.isAvailable else { return false }
        marksExpanded = false
        return loadApplyingRetention()
    }

    /// The inline warning leaves with the pad or the island, so a final
    /// write that fails on the way out falls back to the HUD.
    func commitEdits() {
        flushSave()
        if saveFailed {
            QuickToolHUD.show(
                icon: "exclamationmark.triangle",
                message: FeatureStrings.scratchpad(L10n.shared.language).saveFailed)
        }
    }

    func hide() {
        guard panel != nil else { return }
        commitEdits()
        removeMonitors()
        panel?.orderOut(nil)
        isPinned = false
        isPreviewing = false
        modalInteractionActive = false
    }

    // MARK: - Document

    @discardableResult
    private func loadApplyingRetention() -> Bool {
        if hasLoaded, let document, document != store.lastSavedDocument {
            flushSave()
            return true
        }
        let name = FeatureStrings.scratchpad(L10n.shared.language).pageTitle
        let policy = UserDefaults.standard.string(forKey: DefaultsKey.scratchpadRetention)
        guard let recovered = try? store.load(defaultName: name, retention: .sanitized(policy), now: Date()) else {
            hasLoaded = false
            return false
        }
        apply(recovered)
        hasLoaded = true
        return true
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushSave() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func flushSave() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasLoaded, let document else { return }
        _ = save(document)
    }

    /// A failed write keeps the edits in memory and retries on the next change.
    private func save(_ next: ScratchpadDocument) -> Bool {
        saveFailed = !store.save(next)
        return !saveFailed
    }

    private func apply(_ document: ScratchpadDocument, focus: Bool = false) {
        self.document = document
        pads = document.pads
        selectedPadID = document.selectedID
        let selectedText = document.pads.first(where: { $0.id == document.selectedID })?.text ?? ""
        isReplacingText = true
        text = selectedText
        isReplacingText = false
        if text.isEmpty { isPreviewing = false }
        if focus { focusText() }
    }

    var canCreatePad: Bool { pads.count < ScratchpadDocument.maximumPadCount }
    var canClosePad: Bool { pads.count > 1 }
    var selectedPadName: String {
        pads.first(where: { $0.id == selectedPadID })?.name
            ?? FeatureStrings.scratchpad(L10n.shared.language).pageTitle
    }

    func createPad(defaultName: String) {
        guard let document, let next = document.addingPad(defaultName: defaultName), save(next) else { return }
        apply(next, focus: true)
    }

    @discardableResult
    private func commitTabChange(_ updated: ScratchpadDocument?, focus: Bool = true) -> Bool {
        guard let updated, save(updated) else { return false }
        apply(updated, focus: focus)
        return true
    }

    func selectPad(_ id: UUID) {
        if id != selectedPadID { commitTabChange(document?.selecting(id)) }
    }

    func renamePad(_ id: UUID, to name: String) {
        commitTabChange(document?.renaming(id, to: name), focus: id == selectedPadID)
    }

    @discardableResult
    func closePad(_ id: UUID) -> Bool {
        commitTabChange(document?.removing(id))
    }

    func setModalInteractionActive(_ active: Bool) {
        modalInteractionActive = active
    }

    /// Settings export asks for a current document only when the user invokes
    /// it; normal app launch still performs no scratchpad content read.
    func prepareForSettingsBackup() {
        if hasLoaded { flushSave() } else { loadApplyingRetention() }
    }

    /// Import intentionally replaces settings. Drop the in-memory document so
    /// the termination flush cannot overwrite the restored backup on the way out.
    func prepareForSettingsRestore() {
        pendingSave?.cancel()
        pendingSave = nil
        hasLoaded = false
        document = nil
        store = ScratchpadStore(directoryURL: PrivateFileStore.containerURL, defaults: .standard)
    }

    // MARK: - Actions

    func copyAll() {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareYQUtilitiesSource()
        pasteboard.setString(text, forType: .string)
    }

    /// Clearing goes through the text view when it is up, so one Cmd+Z brings
    /// everything back while the pad stays open. The island passes its own
    /// editor for the same undo there.
    func clear(through editor: NSTextView? = nil) {
        guard !text.isEmpty else { return }
        let target = editor ?? (textView?.window === panel ? textView : nil)
        if let target {
            if target.hasMarkedText() { target.unmarkText() }
            let range = NSRange(location: 0, length: target.string.utf16.count)
            if target.shouldChangeText(in: range, replacementString: "") {
                target.replaceCharacters(in: range, with: "")
                target.didChangeText()
            }
        } else {
            text = ""
        }
        if isPreviewing {
            isPreviewing = false
            focusText()
        }
        flushSave()
    }

    /// A checkbox clicked in the formatted reading flips its box through the
    /// text view when it is up, so the click is one edit that Cmd+Z takes
    /// back and the history typed before it stays. The island passes its own
    /// editor for the same undo there.
    func toggleTask(box: Int, through editor: NSTextView? = nil) {
        let target = editor ?? (textView?.window === panel ? textView : nil)
        if let target, target.hasMarkedText() { target.unmarkText() }
        let source = target?.string ?? text
        guard let change = ScratchpadSupport.taskToggleEdit(box: box, in: source) else { return }
        if let target {
            target.breakUndoCoalescing()
            guard target.shouldChangeText(in: change.range, replacementString: change.replacement) else { return }
            target.replaceCharacters(in: change.range, with: change.replacement)
            target.didChangeText()
        } else {
            text = (source as NSString).replacingCharacters(in: change.range, with: change.replacement)
        }
        flushSave()
    }

    /// The toolbar types the Markdown the user would have typed, through the
    /// text view so one Cmd+Z takes the whole mark back. The island passes its
    /// own editor for the same undo there.
    func apply(_ mark: ScratchpadMark, through editor: NSTextView? = nil) {
        guard !isPreviewing, let target = editor ?? floatingEditor else { return }
        if target.hasMarkedText() { target.unmarkText() }
        target.window?.makeFirstResponder(target)
        let change = ScratchpadSupport.edit(applying: mark, to: target.string, selection: target.selectedRange())
        let original = (target.string as NSString).substring(with: change.range)
        guard change.replacement != original,
              target.shouldChangeText(in: change.range, replacementString: change.replacement) else { return }
        target.replaceCharacters(in: change.range, with: change.replacement)
        target.didChangeText()
        target.setSelectedRange(change.selection)
        target.scrollRangeToVisible(change.selection)
        flushSave()
    }

    private var floatingEditor: NSTextView? {
        guard let textView, textView.window === panel else { return nil }
        return textView
    }

    func toggleMarks() {
        marksExpanded.toggle()
    }

    func togglePreview() {
        guard !text.isEmpty else { return }
        isPreviewing.toggle()
        guard isPreviewing else {
            focusText()
            return
        }
        marksExpanded = false
        if let floatingEditor { hideFindBar(in: floatingEditor) }
        panel?.makeFirstResponder(nil)
    }

    func togglePin() {
        guard isVisible else { return }
        isPinned.toggle()
    }

    func outsideClickPreferenceDidChange() {
        guard isVisible else { return }
        isPinned = !closesOnClickOutside
    }

    /// Activate for dialog input and return focus to the originating host.
    /// The island's dialog floats just above it: a sheet would move and
    /// reskin the borderless surface.
    func exportText(suggestedName: String, from window: NSWindow? = nil) {
        guard !text.isEmpty, !modalInteractionActive, let padID = selectedPadID,
              let sourceWindow = window ?? panel, sourceWindow.isVisible else { return }
        modalInteractionActive = true
        flushSave()
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.plainText]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = suggestedName
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            self?.modalInteractionActive = false
            defer {
                DispatchQueue.main.async {
                    if sourceWindow.isVisible { sourceWindow.makeKey() }
                }
            }
            guard response == .OK, let destination = savePanel.url else { return }
            // Resolve the original tab at confirmation time, including edits
            // made while the independent island dialog remained open.
            do {
                let pads = self?.document?.pads ?? []
                guard let tab = pads.first(where: { $0.id == padID }) else { throw CocoaError(.fileNoSuchFile) }
                try tab.text.write(to: destination, atomically: true, encoding: .utf8)
            } catch {
                QuickToolHUD.show(icon: "exclamationmark.triangle",
                                  message: FeatureStrings.scratchpad(L10n.shared.language).exportFailed)
            }
        }
        if sourceWindow === NotchService.shared.presentationWindow {
            // modalInteractionActive keeps the island's working surface
            // while its independent dialog is up.
            savePanel.level = NSWindow.Level(rawValue: sourceWindow.level.rawValue + 1)
            // Like the sheet it replaces, it stays up while another app is active.
            savePanel.hidesOnDeactivate = false
            savePanel.begin(completionHandler: complete)
            NSApp.activate(ignoringOtherApps: true)
            // Activation alone can leave the nonactivating island holding focus.
            savePanel.makeKeyAndOrderFront(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async { complete(savePanel.runModal()) }
        }
    }

    // MARK: - Focus

    /// The editor registers itself while the pad's view is alive; the service
    /// only ever aims focus and the undoable clear at it.
    func registerTextView(_ view: NSTextView) {
        textView = view
    }

    var previewDocument: (text: String, editor: NSTextView?) { (text, textView) }

    /// Document actions keep focus in their host. Only an explicit show may
    /// bring the floating pad forward while the island or another app is key.
    private func focusText(requiresKeyWindow: Bool = true) {
        guard let panel, panel.isVisible, !requiresKeyWindow || panel.isKeyWindow else { return }
        panel.makeKey()
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, panel.isKeyWindow,
                  let textView = self.textView else { return }
            panel.makeFirstResponder(textView)
            let end = NSRange(location: (textView.string as NSString).length, length: 0)
            textView.setSelectedRange(end)
            textView.scrollRangeToVisible(end)
        }
    }

    // MARK: - Panel

    /// Borderless panels refuse key status by default; the pad needs it so
    /// typing and Esc work without activating the app.
    private final class KeyableScratchpadPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }

        override func sendEvent(_ event: NSEvent) {
            DragSelectionWheel.sendEvent(event, in: self) { super.sendEvent(event) }
        }

        override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?,
                                inMode mode: RunLoop.Mode, dequeue deqFlag: Bool) -> NSEvent? {
            DragSelectionWheel.nextEvent(matching: mask, dequeue: deqFlag, in: self, next: {
                super.nextEvent(matching: $0, until: expiration, inMode: mode, dequeue: deqFlag)
            }, scroll: { ($0.window ?? self).sendEvent($0) })
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = KeyableScratchpadPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 300),
                                           styleMask: [.borderless, .nonactivatingPanel, .resizable],
                                           backing: .buffered,
                                           defer: false)
        panel.title = AppInfo.name
        panel.isReleasedWhenClosed = false
        // Dragging inside the pad must select text, never move the window;
        // the header strip is the handle.
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentMinSize = NSSize(width: 280, height: 220)
        panel.minSize = NSSize(width: 280, height: 220)
        panel.delegate = self
        let host = NSHostingController(rootView: ScratchpadView())
        // No preferred-size tracking: the pad is user-resizable and the view
        // fills whatever frame the panel has.
        host.sizingOptions = []
        panel.contentViewController = host
        // Assigning the content controller shrinks the window to the view's
        // minimum; restore the pad's starting size.
        panel.setContentSize(NSSize(width: 380, height: 300))
        center(panel)
        self.panel = panel
        return panel
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: max(280, frameSize.width), height: max(220, frameSize.height))
    }

    private func center(_ panel: NSPanel) {
        let size = panel.frame.size
        let screen = NSScreen.pointerVisibleFrame
        let x = screen.midX - size.width / 2
        let y = screen.minY + (screen.height - size.height) * 0.58
        panel.setFrame(NSRect(x: max(screen.minX + 16, min(x, screen.maxX - size.width - 16)),
                              y: max(screen.minY + 16, min(y, screen.maxY - size.height - 16)),
                              width: size.width,
                              height: size.height),
                       display: true,
                       animate: false)
    }

    // MARK: - Monitors

    /// Esc always closes the pad, and so does a click anywhere outside it
    /// unless the user asked for a pad that stays put while working in other
    /// apps. The choice is read at click time, so flipping it in Settings
    /// takes effect on an open pad.
    private var closesOnClickOutside: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.scratchpadCloseOnClickOutside)
    }

    /// The export dialog is a click outside the pad by geometry, so saving to
    /// a file must never be what closes it.
    private var dismissesOnOutsideClick: Bool {
        ScratchpadSupport.dismissesOnOutsideClick(isPinned: isPinned,
                                                  exportModalActive: modalInteractionActive)
    }

    private func performFocusedTabShortcut(_ action: ScratchpadFocusedShortcut.Action) {
        switch action {
        case .createPad:
            createPad(defaultName: FeatureStrings.scratchpad(L10n.shared.language).pageTitle)
        case .closeSelectedPad:
            keyboardCloseSelectedPadSerial += 1
        case .hidePad:
            hide()
        case .find:
            performFind(.showFindInterface)
        case .findNext:
            performFind(.nextMatch)
        case .findPrevious:
            performFind(.previousMatch)
        }
    }

    /// The text view runs the find itself; it only has to be told which of the
    /// finder's actions was asked for, and that arrives as a sender's tag.
    func performFind(_ action: NSTextFinder.Action, in editor: NSTextView? = nil) {
        guard let target = editor ?? floatingEditor else { return }
        let focus = action == .showFindInterface || isPreviewing
        if isPreviewing { isPreviewing = false }
        if focus { target.window?.makeFirstResponder(target) }
        sendFind(action, to: target)
    }

    func hideFindBar(in editor: NSTextView) {
        if editor.enclosingScrollView?.isFindBarVisible == true {
            sendFind(.hideFindInterface, to: editor)
        }
    }

    private func sendFind(_ action: NSTextFinder.Action, to editor: NSTextView) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        editor.performTextFinderAction(item)
    }

    private func consumeKey(_ event: NSEvent, in panel: NSPanel) -> Bool {
        if Int(event.keyCode) == kVK_Escape {
            guard textView?.hasMarkedText() != true, !PlainTextEditor.findBarHasKeyboard(in: panel) else {
                return false
            }
            hide()
            return true
        }
        guard !modalInteractionActive,
              event.modifierFlags.intersection([.command, .option, .control]) == .command else { return false }
        let key = event.charactersIgnoringModifiers
        let shifted = event.modifierFlags.contains(.shift)
        guard let command = ScratchpadFocusedShortcut.action(
            charactersIgnoringModifiers: key, commandOnly: true, shift: shifted,
            canCreatePad: canCreatePad, canClosePad: canClosePad
        ) else {
            // Reserve Command-T even when all tabs are occupied.
            return !shifted && key?.lowercased() == "t"
        }
        performFocusedTabShortcut(command)
        return true
    }

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let panel, event.window === panel else { return event }
            return self?.consumeKey(event, in: panel) == true ? nil : event
        }
        clicks.install(on: panel, enabled: { [weak self] in
            self?.dismissesOnOutsideClick == true
        }, dismiss: { [weak self] in self?.hide() })
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clicks.remove()
    }
}
