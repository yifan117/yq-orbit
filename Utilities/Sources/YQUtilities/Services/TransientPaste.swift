// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Separate history capture from delivery and stage complete clipboard snapshots.

import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Temporarily places plain text on the general pasteboard, pastes it, then
/// restores the previous content if the user did not copy something else.
/// All pasteboard reads share the app's serial lane because promised data can
/// block while its owning process renders it.
final class TransientPaste {
    static let shared = TransientPaste()

    private static let restoreDelay: TimeInterval = 0.5

    private struct Restore {
        let snapshot: [NSPasteboardItem]
        let changeCount: Int
    }
    private var pendingRestore: Restore?
    private var restoreWork: DispatchWorkItem?
    private var isPerforming = false
    private let historyRestores = DispatchGroup()
    private static let historyGate = MainThreadGate(
        schedule: MainThreadGate.runLoopScheduler,
        limits: .init(start: 0.05, startAfterStall: 0.01, run: 0.05)
    )

    /// A history pick never takes over another paste's pending restore. Wait
    /// with the user's clipboard intact, then use the panel's directed keys.
    func pasteHistoryText(_ text: String, targetPID: pid_t, expectedChangeCount: Int,
                          request: ClipboardHistoryPasteRequest,
                          isCurrent: @escaping () -> Bool, didFail: @escaping () -> Void) {
        guard Thread.isMainThread, !text.isEmpty, targetPID > 0, !isPerforming,
              pendingRestore == nil, request.isValid
        else { didFail(); return }
        if Self.modifiersHeld {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                self.pasteHistoryText(text, targetPID: targetPID, expectedChangeCount: expectedChangeCount,
                                      request: request, isCurrent: isCurrent, didFail: didFail)
            }
            return
        }

        guard isCurrent() else { didFail(); return }
        isPerforming = true
        func capture(_ expired: () -> Bool) -> [NSPasteboardItem]? {
            let board = NSPasteboard.general
            func owned() -> Bool { request.isValid && board.changeCount == expectedChangeCount }
            guard owned(), Self.canReadForHistory(board) else { return nil }
            return Self.snapshot(of: board, forHistory: true) { !expired() && owned() }
        }
        GeneralPasteboardAccess.shared.async(timeout: 5, capture, then: { snapshot in
            if let snapshot, request.isValid, isCurrent(), !Self.modifiersHeld {
                self.deliverHistoryText(text, targetPID: targetPID, expected: expectedChangeCount,
                                        snapshot: snapshot, request: request, isCurrent: isCurrent, didFail: didFail)
            } else {
                self.isPerforming = false
                didFail()
            }
        })
    }

    /// Register cleanup before claiming the board. Even if the main thread
    /// starts quitting during writeObjects, cancellation queues the restore
    /// directly behind the write. Only the pasteboard queue touches owned.
    private func deliverHistoryText(_ text: String, targetPID: pid_t, expected: Int,
                                    snapshot: [NSPasteboardItem], request: ClipboardHistoryPasteRequest,
                                    isCurrent: @escaping () -> Bool, didFail: @escaping () -> Void) {
        var owned: Int?
        historyRestores.enter()
        request.onCancel = {
            GeneralPasteboardAccess.shared.async({ () -> Int? in
                defer { self.historyRestores.leave() }
                return owned.flatMap { Self.restoreHistoryClipboard(snapshot, ifOwned: $0) }
            }) { restored in
                if let restored { ClipboardHistoryService.shared.ignoreNextChange(upTo: restored) }
                self.isPerforming = false
            }
        }

        // The queue retains ownership even if the temporary write failed.
        // Only a successful write can authorise sending the shortcut.
        GeneralPasteboardAccess.shared.async({ () -> Int? in
            guard let write = Self.writeHistoryText(text, expected: expected,
                                                    request: request, isCurrent: isCurrent) else { return nil }
            owned = write.changeCount
            return write.succeeded ? write.changeCount : nil
        }) { count in
            func fail() {
                request.cancel()
                didFail()
            }
            guard let count else { return fail() }
            ClipboardHistoryService.shared.ignoreNextChange(upTo: count)
            Self.postHistoryShortcut(to: targetPID, changeCount: count, request: request,
                                     isCurrent: isCurrent) { sent in
                guard sent else { return fail() }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay) { request.cancel() }
            }
        }
    }

    /// Both history surfaces prepare events on main. Bracket the main-thread
    /// checks with ownership reads on the pasteboard lane. Its last read may
    /// itself stall, so check the cached layout and keyboard again before posting.
    static func postHistoryShortcut(to pid: pid_t, changeCount: Int, request: ClipboardHistoryPasteRequest,
                                    isCurrent: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        guard request.isValid, isCurrent() else { completion(false); return }
        let key = GlobalShortcut.pasteKeyCode
        guard let post = ClipboardHistoryService.preparePasteShortcut(to: pid, key: key) else {
            completion(false)
            return
        }
        let deadline = DispatchTime.now() + 0.15
        func inTime() -> Bool { request.isValid && DispatchTime.now() < deadline }
        func deliver() -> Bool {
            let board = NSPasteboard.general
            guard inTime(), board.changeCount == changeCount else { return false }
            let allowed = confirmOnMain { isCurrent() && !IsSecureEventInputEnabled() }
            guard allowed, board.changeCount == changeCount else { return false }
            guard GlobalShortcut.pasteKeyCode == key, !modifiersHeld, inTime() else { return false }
            post()
            return true
        }
        GeneralPasteboardAccess.shared.async(deliver, then: completion)
    }

    static func confirmOnMain(_ check: @escaping () -> Bool) -> Bool {
        if Thread.isMainThread { return check() }
        guard case .completed(true) = historyGate.run(check) else { return false }
        return true
    }

    /// Called only on quit, after cancellation. Never wait for a promised
    /// snapshot or a main-queue callback, and cap even a stalled pboard.
    func finishHistoryRestoreBeforeTermination() {
        _ = historyRestores.wait(timeout: .now() + 0.25)
    }

    static var modifiersHeld: Bool {
        !CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl]).isEmpty
    }

    private static func canReadForHistory(_ board: NSPasteboard) -> Bool {
        #if compiler(>=6.1)
        if #available(macOS 15.4, *) {
            switch board.accessBehavior {
            case .alwaysAllow, .default: break
            default: return false
            }
        }
        #endif
        return safeToSnapshot(board.types ?? [])
    }

    private static func safeToSnapshot(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        let names = types.map(\.rawValue)
        return !types.contains(.remoteClipboard) && !ClipboardHistorySensitiveText.isConcealed(names)
            && !ClipboardHistorySensitiveText.isTransient(names)
    }

    /// The count returned when claiming the board identifies our write. Never
    /// adopt a count read after writing, which could already be someone else's.
    private static func writeHistoryText(_ text: String, expected: Int,
                                         request: ClipboardHistoryPasteRequest,
                                         isCurrent: @escaping () -> Bool) -> ClipboardHistoryWriteResult? {
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setString(text, forType: .string) else { return nil }
        let board = NSPasteboard.general
        guard request.isValid, board.changeCount == expected, canReadForHistory(board),
              confirmOnMain(isCurrent), board.changeCount == expected,
              !modifiersHeld, request.isValid else { return nil }
        guard let owned = claimHistoryBoard(board) else { return nil }
        let wrote = request.isValid && !modifiersHeld && board.writeObjects([item])
        guard board.changeCount == owned else { return nil }
        return ClipboardHistoryWriteResult(succeeded: wrote, changeCount: owned)
    }

    // The temporary write and restoration both require local-only ownership
    // before the first object is handed to the pasteboard.
    private static func claimHistoryBoard(_ board: NSPasteboard) -> Int? {
        let token = board.prepareForNewContents(with: .currentHostOnly)
        return board.changeCount == token ? token : nil
    }

    private static func restoreHistoryClipboard(_ snapshot: [NSPasteboardItem], ifOwned count: Int) -> Int? {
        let board = NSPasteboard.general
        guard board.changeCount == count, let restored = claimHistoryBoard(board) else { return nil }
        if !snapshot.isEmpty && !board.writeObjects(snapshot) { return nil }
        return restored
    }

    /// Forwards a paste of non-text content without reading promised data,
    /// taking a snapshot or changing the clipboard. It shares the modifier
    /// wait and shortcut handoff used by a temporary text paste.
    @discardableResult
    func pasteCurrentContents(willPostShortcut: (() -> Void)? = nil,
                              didPostShortcut: (() -> Void)? = nil,
                              didFail: (() -> Void)? = nil) -> Bool {
        guard Thread.isMainThread, !isPerforming else { return false }
        isPerforming = true
        GeneralPasteboardAccess.shared.async({ NSPasteboard.general.changeCount }) { changeCount in
            Self.postPasteWhenModifiersReleased(attempt: 0,
                                                expectedChangeCount: changeCount,
                                                willPost: willPostShortcut,
                                                didPost: didPostShortcut,
                                                didFail: didFail) {
                self.isPerforming = false
            }
        }
        return true
    }

    @discardableResult
    func paste(_ text: String,
               admit: () -> Bool = { true },
               prepareShortcut: (() -> Bool)? = nil,
               willPostShortcut: (() -> Void)? = nil,
               didPostShortcut: (() -> Void)? = nil,
               didFail: (() -> Void)? = nil) -> Bool {
        guard Thread.isMainThread else { return false }
        guard !isPerforming else { return false }
        isPerforming = true
        // A snippet can claim its key only once the lane is available.
        // A refusal leaves the previous paste's restore untouched.
        guard admit() else { isPerforming = false; return false }

        let previous = pendingRestore
        restoreWork?.cancel()
        restoreWork = nil

        GeneralPasteboardAccess.shared.async {
            let restore = Self.stage(text, replacing: previous)
            DispatchQueue.main.async {
                guard let restore else {
                    self.isPerforming = false
                    didFail?()
                    return
                }
                ClipboardHistoryService.shared.ignoreNextChange(upTo: restore.changeCount)
                self.pendingRestore = restore
                Self.postPasteWhenModifiersReleased(
                    attempt: 0, expectedChangeCount: restore.changeCount,
                    prepare: prepareShortcut, willPost: willPostShortcut,
                    didPost: didPostShortcut, didFail: didFail
                ) {
                    self.isPerforming = false
                    self.scheduleRestore(snapshot: restore.snapshot, changeCount: restore.changeCount)
                }
            }
        }
        return true
    }

    // This entire transaction runs on the pasteboard queue. During a burst
    // carry forward the original snapshot only while we still own the board.
    private static func stage(_ text: String, replacing previous: Restore?) -> Restore? {
        let board = NSPasteboard.general
        let start = board.changeCount
        let contents: [NSPasteboardItem]
        if let previous, board.changeCount == previous.changeCount {
            contents = previous.snapshot
        } else {
            guard let current = snapshot(of: board) else { return nil }
            contents = current
        }
        guard board.changeCount == start else { return nil }
        board.clearContents()
        if board.setString(text, forType: .string) {
            return Restore(snapshot: contents, changeCount: board.changeCount)
        }
        if !contents.isEmpty { board.writeObjects(contents) }
        return nil
    }

    private func scheduleRestore(snapshot: [NSPasteboardItem], changeCount: Int) {
        func restoreIfOwned() -> Int? {
            let board = NSPasteboard.general
            guard board.changeCount == changeCount else { return nil }
            board.clearContents()
            if !snapshot.isEmpty { board.writeObjects(snapshot) }
            // Even a rejected write leaves a clear that history must ignore.
            return board.changeCount
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restoreWork = nil
            self.pendingRestore = nil
            GeneralPasteboardAccess.shared.async(restoreIfOwned) { count in
                if let count { ClipboardHistoryService.shared.ignoreNextChange(upTo: count) }
            }
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay, execute: work)
    }

    /// Nil means at least one advertised flavor could not be preserved, so the
    /// transient paste fails open instead of clearing incomplete user data.
    private static func snapshot(of pasteboard: NSPasteboard, forHistory: Bool = false,
                                 isCurrent: () -> Bool = { true }) -> [NSPasteboardItem]? {
        guard let items = pasteboard.pasteboardItems else {
            return pasteboard.types?.isEmpty == false ? nil : []
        }
        // A separate marker can come after an item that promises expensive
        // data. Inspect every item's types before asking any provider for bytes.
        if forHistory && !items.allSatisfy({ safeToSnapshot($0.types) }) { return nil }
        func duplicate(_ original: NSPasteboardItem) -> NSPasteboardItem? {
            let result = NSPasteboardItem()
            for type in original.types {
                guard isCurrent(), let bytes = original.data(forType: type) else { return nil }
                let copied = result.setData(bytes, forType: type)
                if forHistory && !copied { return nil }
            }
            return result
        }
        var copies = [NSPasteboardItem]()
        copies.reserveCapacity(items.count)
        for item in items {
            guard let copy = duplicate(item) else { return nil }
            copies.append(copy)
        }
        return copies
    }

    private static func postPasteWhenModifiersReleased(attempt: Int,
                                                       expectedChangeCount: Int,
                                                       prepare: (() -> Bool)? = nil,
                                                       willPost: (() -> Void)?,
                                                       didPost: (() -> Void)?,
                                                       didFail: (() -> Void)?,
                                                       completion: @escaping () -> Void) {
        if modifiersHeld && attempt < 100 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                postPasteWhenModifiersReleased(attempt: attempt + 1, expectedChangeCount: expectedChangeCount,
                                               prepare: prepare, willPost: willPost, didPost: didPost,
                                               didFail: didFail, completion: completion)
            }
            return
        }
        // Count reads can block. Check on the shared lane after the final
        // delay so a fresh copy never triggers a paste or snippet deletion.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            GeneralPasteboardAccess.shared.async({ NSPasteboard.general.changeCount }) { count in
                guard count == expectedChangeCount else {
                    didFail?()
                    completion()
                    return
                }
                postPasteShortcut(prepare: prepare, willPost: willPost, didPost: didPost,
                                  didFail: didFail, completion: completion)
            }
        }
    }

    private static func postPasteShortcut(prepare: (() -> Bool)?, willPost: (() -> Void)?,
                                          didPost: (() -> Void)?, didFail: (() -> Void)?,
                                          completion: @escaping () -> Void) {
        // The key that is ⌘V on the current keyboard. The QWERTY V key is
        // another shortcut on some: ⌘K on Dvorak, ⌘C on Turkish F.
        let paste = GlobalShortcut.pasteKeyCode
        guard let keyDown = CGEvent(keyboardEventSource: nil,
                                    virtualKey: paste,
                                    keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil,
                                  virtualKey: paste,
                                  keyDown: false)
        else {
            didFail?()
            completion()
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        // A cancelled snippet must restore the clipboard without sending
        // either the shortcut or a fallback key to another app.
        guard prepare?() != false else { completion(); return }
        willPost?()
        keyDown.post(tap: .cghidEventTap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            keyUp.post(tap: .cghidEventTap)
            didPost?()
            completion()
        }
    }
}
