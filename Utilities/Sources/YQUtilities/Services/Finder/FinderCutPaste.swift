// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate key decisions, image conversion and file transfers.

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import SwiftUI

/// Cut and paste for files in Finder: ⌘X marks the current selection, ⌘V moves
/// it into the folder you're viewing. A global event tap claims those two
/// shortcuts only while Finder is frontmost and no text field is being edited,
/// so renaming and text editing keep working untouched.
///
/// The decision to swallow a keystroke is made synchronously (in-memory marks +
/// the pasteboard change count + a fast Accessibility role check); the slow
/// parts (reading the Finder selection, moving files) run off the tap thread.
/// Requires Accessibility, and Automation consent for Finder on first use.
final class FinderCutPaste: ObservableObject {
    static let shared = FinderCutPaste()

    struct MarkedItem: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let icon: NSImage
        var name: String { url.lastPathComponent }

        // NSImage isn't Equatable; identity + path is enough to diff the list.
        static func == (lhs: MarkedItem, rhs: MarkedItem) -> Bool {
            lhs.id == rhs.id && lhs.url == rhs.url
        }
    }

    struct MoveResult: Equatable {
        let moved: Int
        let failed: Int
    }

    /// Live state of a move that left its volume (a real copy, not a rename),
    /// so the HUD can show a progress bar for large transfers (issue #168).
    /// `fraction` is nil when the batch's byte total is unknown (directories
    /// in the mix), which the HUD renders as an indeterminate bar.
    struct MoveProgress: Equatable {
        let completed: Int
        let total: Int
        let currentName: String
        let fraction: Double?
    }

    /// Files currently held for a move; drives the feedback HUD.
    @Published private(set) var marked: [MarkedItem] = []
    /// Set briefly after a paste so the HUD can confirm the move.
    @Published private(set) var lastResult: MoveResult?
    /// Set only while a cross-volume move is running; nil for instant moves.
    @Published private(set) var moveProgress: MoveProgress?

    /// Pasteboard change count captured when the cut was made. A ⌘V only turns
    /// into a move while this still matches — if anything else wrote to the
    /// pasteboard since, ⌘V is left as a normal paste.
    private var markedChangeCount = 0

    // An active keyboard tap makes the window server wait for its callback
    // before delivering the key. Keep that callback on a user-interactive
    // run loop so unrelated typing never queues behind the app's main thread.
    private let tapLifecycleLock = NSLock()
    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var shouldStopTapThread = false
    private var pendingTapRestart = false
    private var panel: NSPanel?
    private var resultDismiss: DispatchWorkItem?
    private var operationGeneration = 0
    private var moveInProgress = false
    private var cutPasteEnabled = false
    private var showHUD = true
    private var pasteImageAsFileEnabled = false {
        didSet {
            // Cut may keep the same tap alive across an off/on cycle.
            if !pasteImageAsFileEnabled { tapLifecycleLock.withLock { fallbackGeneration &+= 1 } }
        }
    }

    private var fallbackGeneration = 0
    private var imagePasteInProgress = false
    private var appObserver: NSObjectProtocol?

    private static let finderBundleID = "com.apple.finder"
    private static let syntheticPasteMarker: Int64 = 0x564F5249
    private static let maxRawImageBytes = 64 * 1024 * 1024

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    var isRunning: Bool { tapLifecycleLock.withLock { tap != nil } }

    private var isFinderFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderBundleID
    }

    /// Applies the persisted preference; safe to call repeatedly.
    func syncWithPreferences() {
        let available = AppFeature.finderCutPaste.isAvailable
        cutPasteEnabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.finderCutPasteEnabled)
        showHUD = UserDefaults.standard.object(forKey: DefaultsKey.finderCutPasteShowHUD) as? Bool ?? true
        pasteImageAsFileEnabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.finderPasteImageAsFile)
        if SessionActivitySupport.tapShouldRun(featureWanted: cutPasteEnabled || pasteImageAsFileEnabled,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            installTap()
        } else {
            removeTap()
        }
        if cutPasteEnabled {
            installAppObserver()
        } else {
            removeAppObserver()
            clearMarks()
        }
        refreshPanel()
    }

    /// Force-stops the tap regardless of the preference. Used before the app
    /// resets its own permissions, so a revoked Accessibility grant can never
    /// leave a live tap behind.
    func suspend() {
        removeTap()
        removeAppObserver()
        clearMarks()
    }

    private func installAppObserver() {
        guard appObserver == nil else { return }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleApplicationActivation()
        }
    }

    private func removeAppObserver() {
        if let observer = appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appObserver = nil
        }
    }

    private func handleApplicationActivation() {
        guard cutPasteEnabled else { return }
        refreshPanel()
    }

    // MARK: - Event tap

    private func installTap() {
        let worker = tapLifecycleLock.withLock { () -> Thread? in
            guard tapThread == nil else {
                pendingTapRestart = pendingTapRestart || shouldStopTapThread
                return nil
            }
            shouldStopTapThread = false
            pendingTapRestart = false
            let worker = FinderKeyTapDriver.worker("YQUtilities File Shortcuts") { [weak self] in
                self?.runEventTap()
            }
            tapThread = worker
            return worker
        }
        worker?.start()
    }

    private func removeTap() {
        let (port, loop) = tapLifecycleLock.withLock {
            fallbackGeneration &+= 1
            pendingTapRestart = false
            shouldStopTapThread = tapThread != nil
            return (tap, tapRunLoop)
        }
        FinderKeyTapDriver.stop(port, loop)
    }

    private func runEventTap() {
        let created = FinderKeyTapDriver.serve(
            owner: self, placement: .headInsertEventTap,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<FinderCutPaste>.fromOpaque(context).takeUnretainedValue()
                return service.route(type: type, event: event)
            },
            prepare: { loop in
                tapLifecycleLock.withLock {
                    tapRunLoop = loop
                    return !shouldStopTapThread
                }
            },
            attach: { port in tapLifecycleLock.withLock { tap = port } },
            stopped: { tapLifecycleLock.withLock { shouldStopTapThread } },
            retire: { CFMachPortInvalidate($0) })
        let restart = tapLifecycleLock.withLock {
            let restart = pendingTapRestart && created
            tap = nil
            tapRunLoop = nil
            tapThread = nil
            shouldStopTapThread = false
            pendingTapRestart = false
            return restart
        }
        if restart { installTap() }
    }

    /// Runs on the tap thread. A new key invalidates a queued paste under
    /// the lifecycle lock. Only Command-X/C/V candidates wait for main,
    /// and only as long as `MainThreadGate` allows.
    private func route(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // removeTap() switches the tap off itself, and that is reported
            // here like a disable by the system. A stop under way has nothing
            // to recover: syncing would start the tap again under a suspend().
            let currentTap = tapLifecycleLock.withLock { shouldStopTapThread ? nil : tap }
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let currentTap {
                CGEvent.tapEnable(tap: currentTap, enable: true)
            } else if currentTap != nil {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown,
              event.getIntegerValueField(.eventSourceUserData) != Self.syntheticPasteMarker
        else { return Unmanaged.passUnretained(event) }

        // A later key can start a rename, navigate or retry the paste before
        // the pasteboard queue catches up. Never replay the old shortcut over it.
        tapLifecycleLock.withLock { fallbackGeneration &+= 1 }

        let modifiers = event.flags
        let relevant: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        guard modifiers.intersection(relevant) == .maskCommand else { return .passUnretained(event) }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        guard let command = FinderCutPasteKeySupport.command(forKeyCode: key) else { return .passUnretained(event) }
        let target = event.getIntegerValueField(.eventTargetUnixProcessID)
        let shift = modifiers.contains(.maskShift)
        let consumed = MainThreadGate.mainQueue.runDeciding { pending, commit in
            self.handle(command: command, shift: shift, target: target, pending: pending, commit: commit)
        }
        return consumed ? nil : .passUnretained(event)
    }

    private enum CommandAction {
        case cut, clear, move, image(Int, clear: Bool), passThrough

        var consumesKey: Bool {
            switch self {
            case .cut, .move, .image: return true
            case .clear, .passThrough: return false
            }
        }
    }

    private func action(for command: FinderCutPasteKeySupport.Command, shift: Bool) -> CommandAction? {
        let markedFiles = cutPasteEnabled && !marked.isEmpty
        switch command {
        case .cut: return cutPasteEnabled ? .cut : nil
        case .copy: return markedFiles ? .clear : nil
        case .paste:
            var acceptsImage: Bool { pasteImageAsFileEnabled && !shift && !imagePasteInProgress }
            guard markedFiles || acceptsImage else { return nil }
            let snapshot = NSPasteboard.general.changeCount
            if markedFiles && snapshot == markedChangeCount { return cutPasteEnabled ? .move : nil }
            if acceptsImage { return .image(snapshot, clear: markedFiles) }
            return markedFiles ? .clear : .passThrough
        }
    }

    private func handle(command: FinderCutPasteKeySupport.Command, shift: Bool, target: Int64,
                        pending: () -> Bool, commit: (Bool) -> Bool) {
        guard Permissions.shared.accessibility, SessionActivity.shared.isActive,
              let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == Self.finderBundleID,
              target <= 0 || target == Int64(finder.processIdentifier)
        else { return }
        let generation = operationGeneration
        guard AXIsProcessTrusted(), pending(), !isEditingText(), pending() else { return }

        // A focus or clipboard query may have outlived the gate. Only run
        // the chosen action once the matching event has committed.
        guard let decision = action(for: command, shift: shift),
              NSWorkspace.shared.frontmostApplication == finder,
              SessionActivity.shared.isActive, generation == operationGeneration,
              tapLifecycleLock.withLock({ tap != nil && !shouldStopTapThread }),
              commit(decision.consumesKey) else { return }
        switch decision {
        case .cut: cutAsync()
        case .clear: clearMarks()
        case .move: if !moveInProgress { pasteAsync() }
        case .image(let snapshot, let clear):
            pasteImageAsync(finder: finder, expectedChangeCount: snapshot)
            if clear { clearMarks() }
        case .passThrough: break
        }
    }

    // MARK: - Paste image as file

    private struct NormalPaste {
        let finder: NSRunningApplication
        let delivery: FinderPasteImageSupport.PasteDelivery
        let generation: Int
    }

    /// The event tap only queues the work. Pasteboard decoding, Finder IPC and
    /// disk writes stay off the main run loop; non-image content is handed
    /// back to Finder as the same standard paste shortcut.
    private func pasteImageAsync(finder: NSRunningApplication, expectedChangeCount: Int) {
        imagePasteInProgress = true
        let generation = tapLifecycleLock.withLock { fallbackGeneration }
        let fallback = NormalPaste(finder: finder,
                                   delivery: .init(changeCount: expectedChangeCount),
                                   generation: generation)
        GeneralPasteboardAccess.shared.async { [weak self] in
            let pasteboard = NSPasteboard.general
            let content = FinderPasteImageSupport.read(
                expectedChangeCount: expectedChangeCount,
                changeCount: { pasteboard.changeCount },
                types: { (pasteboard.types ?? []).map(\.rawValue) },
                data: { pasteboard.data(forType: NSPasteboard.PasteboardType($0)) })
            switch content {
            case nil:
                DispatchQueue.main.async { self?.finishImagePaste() }
            case let .image(identifier, bytes)?:
                guard let data = Self.pngData(identifier: identifier, bytes: bytes) else {
                    DispatchQueue.main.async { self?.finishImagePaste(failed: true) }
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let saved = Self.writeImage(data)
                    DispatchQueue.main.async { self?.finishImagePaste(failed: !saved) }
                }
            default:
                DispatchQueue.main.async { self?.postNormalPaste(fallback) }
            }
        }
    }

    private static func pngData(identifier: String, bytes: Data?) -> Data? {
        guard let bytes, bytes.count <= maxRawImageBytes,
              let bitmap = NSBitmapImageRep(data: bytes) else { return nil }
        if identifier == NSPasteboard.PasteboardType.png.rawValue { return bytes }
        guard let encoded = bitmap.representation(using: .png, properties: [:]),
              encoded.count <= maxRawImageBytes else { return nil }
        return encoded
    }

    private static func writeImage(_ data: Data) -> Bool {
        guard let path = FinderBridge.insertionLocationPath() else { return false }
        let file = uniqueDestination(for: FinderPasteImageSupport.fileName(for: Date()),
                                     in: URL(fileURLWithPath: path, isDirectory: true), fm: .default)
        do {
            try data.write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    private func finishImagePaste(failed: Bool = false) {
        imagePasteInProgress = false
        if failed { NSSound.beep() }
    }

    private func postNormalPaste(_ request: NormalPaste) {
        finishImagePaste()
        let finder = request.finder
        let delivery = request.delivery
        let pid = finder.processIdentifier
        guard pid > 0, pasteImageAsFileEnabled, delivery.isPending,
              NSWorkspace.shared.frontmostApplication == finder,
              let source = CGEventSource(stateID: .hidSystemState) else { return }
        source.userData = Self.syntheticPasteMarker
        delivery.watchLayout()
        let code = CGKeyCode(FinderCutPasteKeySupport.keyCode(for: .paste))

        // Stage a complete, layout-specific chord before queueing either edge.
        var chord: [CGEvent] = []
        for down in [true, false] {
            guard let edge = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            else { return }
            edge.flags = .maskCommand
            chord.append(edge)
        }

        GeneralPasteboardAccess.shared.async { [weak self, chord] in
            guard let self, delivery.isPending, finder.isActive, !finder.isTerminated,
                  let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  SessionActivitySupport.isOnConsole(session),
                  !KeepAwakeAutomationSupport.isScreenLocked(sessionDictionary: session),
                  FinderCutPasteKeySupport.keyCode(for: .paste) == Int64(code) else { return }

            // The pasteboard read can block. Check local cancellation last
            // and never split an accepted pair across queue turns.
            guard delivery.accepts(changeCount: NSPasteboard.general.changeCount),
                  SessionActivity.shared.isActive else { return }
            let current = self.tapLifecycleLock.withLock {
                self.tap != nil && !self.shouldStopTapThread && self.fallbackGeneration == request.generation
            }
            guard current else { return }
            for edge in chord { edge.postToPid(pid) }
        }
    }

    /// True when the keyboard focus is in an editable text control, so cut/copy/
    /// paste shortcuts must be left to the system (e.g. renaming a file).
    private func isEditingText() -> Bool {
        let system = AXUIElementCreateSystemWide()
        // No cap here: on the system-wide element a timeout is the default for
        // every question this process asks, whoever asks it (#938).
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, "AXFocusedUIElement" as CFString, &focused) == .success,
              let focused,
              // Type-check before casting: this runs inside the event tap, so
              // an unexpected CF type must degrade gracefully, never crash.
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &roleRef) == .success,
              let role = roleRef as? String else { return false }
        // Stable public AX role strings; literals dodge CFString/String import quirks.
        return ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField"].contains(role)
    }

    // MARK: - Cut

    private func cutAsync() {
        operationGeneration += 1
        let generation = operationGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let urls = FinderBridge.selectionURLs()
            DispatchQueue.main.async {
                guard let self, generation == self.operationGeneration else { return }
                self.applyCut(urls)
            }
        }
    }

    private func applyCut(_ urls: [URL]) {
        guard !urls.isEmpty else { clearMarks(); return }
        moveInProgress = false
        moveProgress = nil
        marked = urls.map { MarkedItem(url: $0, icon: NSWorkspace.shared.icon(forFile: $0.path)) }
        // Also place the files on the pasteboard so a normal ⌘V elsewhere still
        // works as a copy, and so the move guard has a change count to anchor to.
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        markedChangeCount = pb.changeCount
        lastResult = nil
        refreshPanel()
    }

    // MARK: - Paste (move)

    private func pasteAsync() {
        guard !moveInProgress else { return }
        moveInProgress = true
        operationGeneration += 1
        let generation = operationGeneration
        let urls = marked.map(\.url)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let summary = Self.transfer(urls, reportingTo: self, generation: generation)
            DispatchQueue.main.async {
                self?.finishPaste(generation: generation, moved: summary.moved,
                                  failed: summary.failed, stillCut: summary.remaining)
            }
        }
    }

    private struct TransferSummary {
        var moved = 0
        var failed = 0
        var remaining = [URL]()
    }

    private static func transfer(_ files: [URL], reportingTo observer: FinderCutPaste?,
                                 generation: Int) -> TransferSummary {
        guard let path = FinderBridge.insertionLocationPath() else {
            return TransferSummary(failed: files.count)
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let plan = progressPlan(urls: files, dir: directory)
        var result = TransferSummary()
        var bytes: Int64 = 0
        for (offset, file) in files.enumerated() {
            let name = file.lastPathComponent
            if plan.showsProgress {
                let fraction = CutPasteProgressSupport.fraction(finishedBytes: bytes, currentBytes: 0,
                                                               totalBytes: plan.totalBytes)
                observer?.publishProgress(generation: generation, completed: offset,
                                          total: files.count, name: name, fraction: fraction)
            }
            var monitor: DispatchSourceTimer?
            let outcome = move(file, into: directory, fm: .default) { target in
                guard plan.showsProgress && plan.totalBytes > 0 else { return }
                monitor = observer?.makeBytePoller(destination: target, generation: generation,
                                                   completed: offset, total: files.count, name: name,
                                                   finishedBytes: bytes, totalBytes: plan.totalBytes)
            }
            monitor?.cancel()
            bytes += plan.sizes[offset] ?? 0
            switch outcome {
            case .failed: result.failed += 1
            case .moved: result.moved += 1
            case .needsPrivileges: result.remaining.append(file)
            }
        }
        guard !result.remaining.isEmpty else { return result }
        let request = FinderBridge.move(result.remaining, into: directory)
        let reconciled = CutPastePrivilegeSupport.reconcile(result.remaining, into: directory,
                                                            canceled: request.canceled, fm: .default)
        result.moved += reconciled.moved
        result.failed += reconciled.failed
        result.remaining = reconciled.stillCut
        return result
    }

    /// Sizes up a batch before moving it. Progress only shows when at least
    /// one item leaves its volume — everything else is a rename and finishes
    /// before a bar could even appear. Byte totals only count regular files;
    /// a directory in the batch makes the total unknowable cheaply, so the
    /// bar falls back to indeterminate while the item counter keeps moving.
    private static func progressPlan(urls: [URL],
                                     dir: URL) -> (showsProgress: Bool, totalBytes: Int64, sizes: [Int64?]) {
        let volume = volumeIdentity(of: dir)
        var crossVolume = false
        let sizes = urls.map { file -> Int64? in
            if CutPasteProgressSupport.isCrossVolume(source: volumeIdentity(of: file), destination: volume) {
                crossVolume = true
            }
            guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, let bytes = info.fileSize else { return nil }
            return Int64(bytes)
        }
        let known = sizes.compactMap { $0 }
        return (crossVolume, sizes.count == known.count ? known.reduce(0, +) : 0, sizes)
    }

    private static func volumeIdentity(of url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    /// Samples the growing destination file while `FileManager` copies it, so
    /// the bar advances within a single large file. Reading the size is one
    /// stat call and can never disturb the move itself.
    private func makeBytePoller(destination: URL,
                                generation: Int,
                                completed: Int, total: Int,
                                name: String,
                                finishedBytes: Int64,
                                totalBytes: Int64) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + CutPasteProgressSupport.pollInterval,
                       repeating: CutPasteProgressSupport.pollInterval)
        timer.setEventHandler { [weak self] in
            let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
            let current = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            self?.publishProgress(generation: generation,
                                  completed: completed, total: total,
                                  name: name,
                                  fraction: CutPasteProgressSupport.fraction(
                                      finishedBytes: finishedBytes,
                                      currentBytes: current,
                                      totalBytes: totalBytes))
        }
        timer.resume()
        return timer
    }

    private func publishProgress(generation: Int,
                                 completed: Int, total: Int,
                                 name: String,
                                 fraction: Double?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.operationGeneration, self.moveInProgress else { return }
            self.moveProgress = MoveProgress(completed: completed, total: total,
                                             currentName: name, fraction: fraction)
            self.refreshPanel()
        }
    }

    private func finishPaste(generation: Int, moved: Int, failed: Int, stillCut: [URL]) {
        guard generation == operationGeneration else { return }
        // Invalidate the generation so a progress publish still in flight from
        // a just-cancelled poller can't revive the moving state after this.
        operationGeneration += 1
        moveInProgress = false
        moveProgress = nil
        marked = stillCut.isEmpty ? [] : marked.filter { stillCut.contains($0.url) }
        if marked.isEmpty {
            markedChangeCount = 0
        }
        guard moved > 0 || failed > 0 else {
            refreshPanel()
            return
        }
        lastResult = MoveResult(moved: moved, failed: failed)
        refreshPanel()
        scheduleResultDismiss()
    }

    private enum MoveOutcome {
        case moved
        case failed
        case needsPrivileges
    }

    /// `willCopy` fires with the final destination just before the actual
    /// move, and only when one happens (not for no-op moves into the same
    /// folder), so the caller can watch the destination grow.
    private static func move(_ src: URL, into dir: URL, fm: FileManager,
                             willCopy: (URL) -> Void = { _ in }) -> MoveOutcome {
        // Resolve a no-op before probing the source. A repeated request to
        // the same folder succeeds without creating a progress watcher.
        let parent = src.deletingLastPathComponent().standardizedFileURL
        guard parent.path != dir.standardizedFileURL.path else { return .moved }
        guard fm.fileExists(atPath: src.path) else { return .failed }

        let target = uniqueDestination(for: src.lastPathComponent, in: dir, fm: fm)
        do {
            willCopy(target)
            try fm.moveItem(at: src, to: target)
        } catch where CutPastePrivilegeSupport.needsPrivileges(error) {
            return .needsPrivileges
        } catch {
            return .failed
        }
        return .moved
    }

    /// Appends " 2", " 3"… before the extension when a name already exists,
    /// matching how Finder de-duplicates.
    private static func uniqueDestination(for name: String, in dir: URL, fm: FileManager) -> URL {
        var candidate = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        repeat {
            let next = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = dir.appendingPathComponent(next)
            n += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    // MARK: - Marks / panel

    func clearMarks() {
        guard !marked.isEmpty || lastResult != nil else { return }
        resetCutState(clearOwnedPasteboard: false)
    }

    func cancelPendingCut() {
        guard !marked.isEmpty || lastResult != nil else { return }
        resetCutState(clearOwnedPasteboard: true)
    }

    private func resetCutState(clearOwnedPasteboard: Bool) {
        resultDismiss?.cancel()
        resultDismiss = nil
        let shouldClearPasteboard = clearOwnedPasteboard
            && !marked.isEmpty
            && NSPasteboard.general.changeCount == markedChangeCount
        operationGeneration += 1
        moveInProgress = false
        moveProgress = nil
        marked = []
        markedChangeCount = 0
        lastResult = nil
        if shouldClearPasteboard {
            NSPasteboard.general.clearContents()
        }
        refreshPanel()
    }

    private func scheduleResultDismiss() {
        resultDismiss?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.lastResult = nil
            self?.refreshPanel()
        }
        resultDismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func refreshPanel() {
        guard showHUD, lastResult != nil || moveProgress != nil || (!marked.isEmpty && isFinderFrontmost) else {
            panel?.orderOut(nil)
            return
        }
        let panel = ensurePanel()
        let view = panel.contentViewController!.view
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let screen = NSScreen.pointerVisibleFrame
        let frame = NSRect(x: screen.midX - size.width / 2,
                           y: screen.maxY - size.height - 14,
                           width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = OverlayPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingController(rootView: CutFeedbackView().environmentObject(self))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        self.panel = panel
        return panel
    }
}

// The services own their locks and restart policies. The worker owns the
// run-loop source for the whole lifetime of a single key tap.
enum FinderKeyTapDriver {
    static func worker(_ name: String, body: @escaping () -> Void) -> Thread {
        let thread = Thread { autoreleasepool { body() } }
        thread.name = name
        thread.qualityOfService = .userInteractive
        return thread
    }

    static func stop(_ port: CFMachPort?, _ loop: CFRunLoop?) {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
        CFRunLoopWakeUp(loop)
    }

    // Only a creation failure should abandon a pending restart.
    static func serve(owner: AnyObject, placement: CGEventTapPlacement, callback: CGEventTapCallBack,
                      prepare: (CFRunLoop) -> Bool, attach: (CFMachPort) -> Void, stopped: () -> Bool,
                      retire: (CFMachPort) -> Void) -> Bool {
        let loop: CFRunLoop = CFRunLoopGetCurrent()
        guard prepare(loop) else { return true }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: placement, options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue), callback: callback,
            userInfo: Unmanaged.passUnretained(owner).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        attach(port)
        CFRunLoopAddSource(loop, source, .commonModes)
        defer {
            CGEvent.tapEnable(tap: port, enable: false)
            CFRunLoopRemoveSource(loop, source, .commonModes)
            retire(port)
        }
        CGEvent.tapEnable(tap: port, enable: true)
        if !stopped() { CFRunLoopRun() }
        return true
    }
}

/// Reads the current Finder selection and the folder a paste would land in,
/// sending the Apple Events IN-PROCESS (see `AppleScriptRunner`) so the Finder
/// Automation consent is attributed to this app — stable across updates and
/// re-requested if it was lost — which is why the cut HUD had stopped appearing
/// for some users. Same Finder Automation permission as before; nothing new.
/// Callers run this off the main thread so a slow Finder never blocks the UI or
/// the event taps.
enum FinderBridge {
    private static let finderBundleID = "com.apple.finder"

    static func selectionURLs(requestPermission: Bool = true) -> [URL] {
        let allowed = requestPermission
            ? AppleScriptRunner.consentToAutomate(bundleID: finderBundleID)
            : Permissions.automationStatus(for: .finder) == .granted
        guard allowed else { return [] }
        let script = """
        tell application "Finder"
            set out to ""
            repeat with f in (get selection)
                set out to out & (POSIX path of (f as alias)) & linefeed
            end repeat
            return out
        end tell
        """
        let result = AppleScriptRunner.run(script)
        guard result.ok else { return [] }
        return result.output.split(whereSeparator: \.isNewline)
            .map { URL(fileURLWithPath: String($0)) }
    }

    static func move(_ urls: [URL], into dir: URL) -> (ok: Bool, canceled: Bool) {
        guard AppleScriptRunner.consentToAutomate(bundleID: finderBundleID) else {
            return (false, false)
        }
        let targets = urls
            .map { "set end of targets to (POSIX file \(AppleScriptRunner.literal($0.path)) as alias)" }
            .joined(separator: "\n")
        let script = """
        with timeout of 600 seconds
            tell application "Finder"
                set targets to {}
                \(targets)
                move targets to folder (POSIX file \(AppleScriptRunner.literal(dir.path)) as alias) without replacing
            end tell
        end timeout
        """
        let result = AppleScriptRunner.runDetailed(script)
        return (result.ok, result.errorNumber == -128)
    }

    static func insertionLocationPath(requestPermission: Bool = true) -> String? {
        let allowed = requestPermission
            ? AppleScriptRunner.consentToAutomate(bundleID: finderBundleID)
            : Permissions.automationStatus(for: .finder) == .granted
        guard allowed else { return nil }
        let script = """
        tell application "Finder"
            return POSIX path of (insertion location as alias)
        end tell
        """
        // A folder suggestion is optional and must not hold the chooser up
        // for AppleScript's default two-minute timeout when Finder is busy.
        let result = AppleScriptRunner.run(requestPermission ? script : "with timeout of 1 second\n\(script)\nend timeout")
        guard result.ok else { return nil }
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}
