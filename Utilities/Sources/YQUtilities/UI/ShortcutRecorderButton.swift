// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ShortcutRecorderButton: NSViewRepresentable {
    let shortcut: GlobalShortcut
    let isEnabled: Bool
    /// Shown inside the field while it is listening. Short on purpose: the
    /// sentence explaining what to do lives in the caption under the row, so
    /// the field never has to grow to fit it.
    let waitingTitle: String
    var requiresModifier = true
    /// When set, the button shows this instead of the shortcut, meaning "no
    /// shortcut assigned"; clicking still records a new one.
    var emptyTitle: String? = nil
    /// Set by rows whose shortcut may be removed. Delete on its own then takes
    /// the shortcut off instead of trying to record.
    var clearAction: (() -> Void)? = nil
    /// Fired when the combination never reached us, so the row can say why.
    var notCapturedAction: (() -> Void)? = nil
    /// Lets the row show its caption exactly while the field is listening.
    var recordingChanged: ((Bool) -> Void)? = nil
    /// For local shortcuts whose typed character also depends on Caps Lock.
    /// When supplied, this handles capture instead of the ordinary callback.
    var captureWithFlagsAction: ((GlobalShortcut, CGEventFlags) -> Void)? = nil
    /// Only hold-trigger fields opt into recording a chord without a key.
    var captureModifiersAction: ((GlobalShortcutModifiers) -> Void)? = nil
    let invalidAction: () -> Void
    let captureAction: (GlobalShortcut) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        // One font in every state. The field used to swap a monospaced cap for
        // a proportional sentence, which changed its width mid-interaction.
        button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        button.bezelColor = NSColor(UtilityStyle.peach).withAlphaComponent(0.16)
        // A translation longer than the field trims instead of spilling over
        // the label beside it.
        button.cell?.lineBreakMode = .byTruncatingTail
        button.target = button
        button.action = #selector(RecorderButton.beginRecording)
        apply(to: button)
        return button
    }

    func updateNSView(_ nsView: RecorderButton, context: Context) {
        apply(to: nsView)
    }

    /// The SwiftUI frame decides the width, never the title. An AppKit view's
    /// intrinsic size otherwise wins over the frame, so the field grew with
    /// its own text and slid over the column beside it (issue #308). The
    /// height is the bezel's own, so the control is never drawn short.
    func sizeThatFits(_ proposal: ProposedViewSize,
                      nsView: RecorderButton,
                      context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        return CGSize(width: proposal.width ?? intrinsic.width, height: intrinsic.height)
    }

    static func dismantleNSView(_ nsView: RecorderButton, coordinator: ()) {
        // The view can go away mid-recording (a sheet closing, a page swap).
        // Nothing else would give the app's own shortcuts back. The row is
        // going away with it, so drop the callback first rather than touch its
        // state while SwiftUI is taking it apart.
        nsView.recordingChanged = nil
        nsView.stopRecording()
    }

    private func apply(to button: RecorderButton) {
        button.requiresModifier = requiresModifier
        button.shortcut = shortcut
        button.waitingTitle = waitingTitle
        button.emptyTitle = emptyTitle
        button.clearAction = clearAction
        button.notCapturedAction = notCapturedAction
        button.recordingChanged = recordingChanged
        button.captureWithFlagsAction = captureWithFlagsAction
        button.captureModifiersAction = captureModifiersAction
        button.invalidAction = invalidAction
        button.captureAction = captureAction
        button.isEnabled = isEnabled
        button.refreshTitle()
    }
}

final class RecorderButton: NSButton {
    var requiresModifier = true
    var shortcut = GlobalShortcut.keepAwakeDefault
    var waitingTitle = ""
    var emptyTitle: String?
    var clearAction: (() -> Void)?
    var notCapturedAction: (() -> Void)?
    var recordingChanged: ((Bool) -> Void)?
    var captureWithFlagsAction: ((GlobalShortcut, CGEventFlags) -> Void)?
    var captureModifiersAction: ((GlobalShortcutModifiers) -> Void)?
    private var modifierRecording = ModifierShortcutRecording()
    var invalidAction: (() -> Void)?
    var captureAction: ((GlobalShortcut) -> Void)?
    private var isRecording = false
    /// True once a Control, Option or Command combination went down while the
    /// field was listening and no key has arrived since. If the modifiers then
    /// come all the way back up with nothing in between, the key never reached
    /// us: something upstream consumed it.
    private var awaitingKeyForHeldModifiers = false
    private var observers: [NSObjectProtocol] = []

    override var acceptsFirstResponder: Bool { true }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        guard isRecording else { return }
        // Last resort. Leaving the app's shortcuts suspended, or the
        // recording tap eating the keyboard, would be worse than the bug
        // this fixes, so give both back even from here.
        if Thread.isMainThread {
            ShortcutRecordingTap.end()
            ShortcutCapture.end()
        } else {
            DispatchQueue.main.async {
                ShortcutRecordingTap.end()
                ShortcutCapture.end()
            }
        }
    }

    @objc func beginRecording() {
        guard isEnabled, !isRecording else { return }
        // Take the keyboard first: a field that believes it is listening while
        // some other view holds the keys would suspend the app's shortcuts and
        // never see the press that gives them back.
        if window?.firstResponder !== self {
            guard window?.makeFirstResponder(self) == true else { return }
        }
        isRecording = true
        awaitingKeyForHeldModifiers = false
        modifierRecording = ModifierShortcutRecording()
        ShortcutCapture.begin()
        // The tap keeps the typed combination to the field: without it, a
        // combination the system or another app answers to performs that
        // action while being recorded. When the tap cannot exist (no
        // Accessibility), the view events below still record as before.
        ShortcutRecordingTap.begin { [weak self] keyCode, modifiers, flags in
            guard let self, self.isRecording else { return }
            self.handleRecordingKey(keyCode: keyCode, modifiers: modifiers, flags: flags)
        }
        observeExits()
        refreshTitle()
        recordingChanged?(true)
    }

    /// Every route out of recording lands here, and it is safe to call when
    /// nothing is being recorded.
    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        awaitingKeyForHeldModifiers = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        ShortcutRecordingTap.end()
        ShortcutCapture.end()
        refreshTitle()
        recordingChanged?(false)
    }

    /// Combinations built with Control, Option or Command are offered to the
    /// view hierarchy before the app's own menu, so this is where nearly every
    /// recordable press arrives. Without it the menu answered first and the
    /// app closed its window on Command W or quit on Command Q instead of
    /// recording them (issue #308).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        handleRecordingKey(event)
        return true
    }

    /// Keys with no Control, Option or Command never reach the key equivalent
    /// path, so Escape, Delete and plain keys land here.
    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        handleRecordingKey(event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else {
            super.flagsChanged(with: event)
            return
        }
        let modifiers = GlobalShortcutModifiers(eventFlags: event.modifierFlags)
        guard let accept = captureModifiersAction else {
            // Ignore partial releases until the entire chord is up.
            if modifiers.hasPrimaryModifier {
                awaitingKeyForHeldModifiers = true
            } else if awaitingKeyForHeldModifiers && modifiers.isEmpty {
                awaitingKeyForHeldModifiers = false
                notCapturedAction?()
            }
            return
        }

        let unsupported = event.modifierFlags.contains(.function)
        let candidate = modifierRecording.flagsChanged(modifiers, hasUnsupportedModifier: unsupported)
        guard let chord = candidate else {
            if unsupported { invalidAction?() }
            return
        }
        guard !unsupported, chord.isValidWindowDirectionalTrigger else {
            invalidAction?()
            return
        }
        stopRecording()
        accept(chord)
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopRecording() }
    }

    private func handleRecordingKey(_ event: NSEvent) {
        handleRecordingKey(keyCode: Int64(event.keyCode),
                           modifiers: GlobalShortcutModifiers(eventFlags: event.modifierFlags),
                           flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))
    }

    /// The one recording path, fed by the swallowing tap or, without it, by
    /// the view events above.
    private func handleRecordingKey(keyCode: Int64, modifiers: GlobalShortcutModifiers,
                                    flags: CGEventFlags) {
        // A key arrived, so the modifiers being held did produce something.
        awaitingKeyForHeldModifiers = false
        modifierRecording.keyPressed()

        switch decision(for: keyCode, modifiers: modifiers, flags: flags) {
        case .cancel: stopRecording()
        case .clear:
            guard let clearAction else { return }
            stopRecording()
            clearAction()
        case .reject(let audible):
            if audible { NSSound.beep() }
            invalidAction?()
        case .record(let value):
            shortcut = value
            stopRecording()
            if let report = captureWithFlagsAction { report(value, flags) }
            else { captureAction?(value) }
        }
    }

    private enum Decision {
        case cancel, clear, reject(audible: Bool), record(GlobalShortcut)
    }

    private func decision(for key: Int64, modifiers: GlobalShortcutModifiers, flags: CGEventFlags) -> Decision {
        if !modifiers.hasPrimaryModifier && key == Int64(kVK_Escape) { return .cancel }
        if GlobalShortcut.clearsShortcut(keyCode: key, modifiers: modifiers) { return .clear }
        let value = GlobalShortcut(keyCode: key, modifiers: modifiers)
        if requiresModifier { return value.isValid ? .record(value) : .reject(audible: true) }
        // Fn may belong to the key itself, e.g. a navigation key.
        if flags.contains(.maskSecondaryFn) && !value.syntheticEventFlags.contains(.maskSecondaryFn) {
            return .reject(audible: false)
        }
        return value.hasPrintableKey ? .record(value) : .reject(audible: true)
    }

    /// Watchers that exist only while the field is listening. Each one is a
    /// way out of recording that no key press would announce.
    private func observeExits() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.stopRecording()
        })
        if let window {
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification,
                                                object: window, queue: .main) { [weak self] _ in
                self?.stopRecording()
            })
        }
    }

    func refreshTitle() {
        if isRecording {
            title = waitingTitle
        } else {
            title = emptyTitle ?? shortcut.displayString
        }
    }
}

struct ShortcutPreferenceRow: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var superKey = SuperKeyService.shared

    private let role: GlobalShortcutRole
    private let isEnabled: Bool
    private let label: String?
    private let symbolName: String?
    private let contextLabel: String?
    private let statusText: String?
    private let statusIsActive: Bool
    private let showsSuperKeyAlternative: Bool
    private let superKeyModifiers: GlobalShortcutModifiers
    private let includeInactiveConflicts: Bool
    private let reservesClearButtonSpace: Bool
    private let onChange: () -> Void
    private let additionalConflict: (GlobalShortcut) -> String?
    @AppStorage private var rawValue: String
    @State private var errorText: String?
    @State private var isRecording = false
    @State private var pendingTakeOver: GlobalShortcut?

    init(role: GlobalShortcutRole,
         isEnabled: Bool = true,
         label: String? = nil,
         symbolName: String? = nil,
         contextLabel: String? = nil,
         statusText: String? = nil,
         statusIsActive: Bool = false,
         showsSuperKeyAlternative: Bool = false,
         superKeyModifiers: GlobalShortcutModifiers = .validMask,
         includeInactiveConflicts: Bool = false,
         reservesClearButtonSpace: Bool = false,
         additionalConflict: @escaping (GlobalShortcut) -> String? = { _ in nil },
         onChange: @escaping () -> Void) {
        self.role = role
        self.isEnabled = isEnabled
        self.label = label
        self.symbolName = symbolName
        self.contextLabel = contextLabel
        self.statusText = statusText
        self.statusIsActive = statusIsActive
        self.showsSuperKeyAlternative = showsSuperKeyAlternative
        self.superKeyModifiers = superKeyModifiers
        self.includeInactiveConflicts = includeInactiveConflicts
        self.reservesClearButtonSpace = reservesClearButtonSpace
        self.additionalConflict = additionalConflict
        self.onChange = onChange
        _rawValue = AppStorage(wrappedValue: role.defaultShortcut.storageValue, role.storageKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                ShortcutRowLabel(title: label ?? l10n.s.shelfHotkeyLabel,
                                 symbolName: symbolName,
                                 contextLabel: contextLabel,
                                 statusText: statusText,
                                 statusIsActive: statusIsActive)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 8) {
                        ShortcutRecorderButton(shortcut: pendingTakeOver ?? shortcut,
                                               isEnabled: isEnabled,
                                               waitingTitle: l10n.s.shortcutPressKeys,
                                               emptyTitle: role.supportsClearing && assignedShortcut == nil
                                                   && pendingTakeOver == nil ? l10n.s.shortcutNone : nil,
                                               clearAction: role.supportsClearing ? clear : nil,
                                               notCapturedAction: { errorText = l10n.s.shortcutNotCaptured },
                                               recordingChanged: { recording in
                                                   isRecording = recording
                                                   if recording {
                                                       errorText = nil
                                                       pendingTakeOver = nil
                                                   }
                                               },
                                               invalidAction: {
                                                   errorText = l10n.s.shortcutInvalid
                                               },
                                               captureAction: save)
                            .frame(width: 108)
                            .disabled(!isEnabled)
                        if role.supportsClearing {
                            Button(action: clear) {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(OrbitPress())
                            .disabled(!isEnabled || assignedShortcut == nil)
                            .help(l10n.s.shortcutClear)
                            .accessibilityLabel(l10n.s.shortcutClear)
                        } else if reservesClearButtonSpace {
                            // Rows beside it have a clear button here; keep the
                            // recorders in one column.
                            Image(systemName: "xmark.circle.fill")
                                .hidden()
                                .accessibilityHidden(true)
                        }
                        Button(l10n.s.shortcutReset, action: reset)
                            .fixedSize()
                            .disabled(!isEnabled || (assignedShortcut == role.defaultShortcut))
                    }
                    if let alternative = superKeyAlternative {
                        Text(String(format: FeatureStrings.shortcuts(l10n.language)
                            .superKeyAlternativeFormat, alternative))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(alternative)
                    }
                }
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if isRecording {
                Text(ShortcutRecordingCaption.text(l10n.s, canClear: role.supportsClearing))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let pendingTakeOver {
                SystemShortcutTakeOverOffer(shortcut: pendingTakeOver,
                                            onAccept: {
                                                rawValue = pendingTakeOver.storageValue
                                                SystemShortcutTakeover.setTakeOver(role.storageKey, true, shortcut: pendingTakeOver)
                                                self.pendingTakeOver = nil
                                                onChange()
                                            },
                                            onDismiss: {
                                                self.pendingTakeOver = nil
                                                errorText = String(format: l10n.s.shortcutConflictFormat, "macOS")
                                            })
            }
        }
        .onChange(of: l10n.language) { _, _ in errorText = nil }
    }

    private var shortcut: GlobalShortcut {
        GlobalShortcut(storageValue: rawValue) ?? role.defaultShortcut
    }

    private var assignedShortcut: GlobalShortcut? {
        role.assignedShortcut(storedValue: { _ in rawValue })
    }

    private func clear() {
        guard role.supportsClearing else { return }
        rawValue = GlobalShortcutRole.clearedShortcutStorageValue
        errorText = nil
        pendingTakeOver = nil
        SystemShortcutTakeover.setTakeOver(role.storageKey, false)
        onChange()
    }

    private func reset() {
        // A cleared combination may now belong to another action. Reset has
        // to pass the same conflict and macOS takeover checks as a new capture.
        pendingTakeOver = nil
        save(role.defaultShortcut)
    }

    private var superKeyAlternative: String? {
        guard showsSuperKeyAlternative, let assignedShortcut else { return nil }
        return assignedShortcut.superKeyAlternative(
            sourceLabel: FeatureStrings.superKey(l10n.language).sourceLabel(superKey.source),
            superKeyModifiers: superKeyModifiers)
    }

    private func save(_ shortcut: GlobalShortcut) {
        func conflictTitle() -> String? {
            if let other = GlobalShortcutRole.conflict(for: shortcut, excluding: role,
                                                        includeInactive: includeInactiveConflicts) {
                return other.title(l10n.s)
            }
            if let extra = additionalConflict(shortcut) { return extra }
            // Roles without a takeover owner only consult the live table.
            guard !role.supportsTakeOver, shortcut.conflictsWithSystemShortcut(for: role) else { return nil }
            return "macOS"
        }
        if let title = conflictTitle() {
            errorText = String(format: l10n.s.shortcutConflictFormat, title)
            return
        }
        // The offer is the last word on a combination: every other check has
        // already passed, so accepting it writes exactly what a save writes.
        switch SystemShortcutTakeoverSupport.recorderDecision(
            shortcut: shortcut,
            conflictsWithMacOS: role.supportsTakeOver
                && SystemShortcutTakeover.conflictsWithMacOS(shortcut, for: role),
            takenOver: SystemShortcutTakeover.isTakenOver(role.storageKey, for: shortcut),
            current: GlobalShortcut(storageValue: rawValue)) {
        case .offer:
            pendingTakeOver = shortcut
            errorText = nil
            return
        case .save(let clearTakeOver):
            rawValue = shortcut.storageValue
            errorText = nil
            if clearTakeOver { SystemShortcutTakeover.setTakeOver(role.storageKey, false) }
        }
        onChange()
    }
}

struct ShortcutRowLabel: View {
    let title: String
    let symbolName: String?
    let contextLabel: String?
    let statusText: String?
    let statusIsActive: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            if let symbolName {
                Image(systemName: symbolName)
                    .foregroundStyle(UtilityStyle.accent)
                    .frame(width: 22, height: 22)
                    .background(UtilityStyle.peach.opacity(0.12), in: Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                if contextLabel != nil || statusText != nil {
                    HStack(spacing: 5) {
                        if let contextLabel {
                            Text(contextLabel)
                        }
                        if contextLabel != nil, statusText != nil {
                            Text("•")
                        }
                        if let statusText {
                            Circle()
                                .fill(statusIsActive ? Color.green : Color.secondary)
                                .frame(width: 5, height: 5)
                            Text(statusText)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}
