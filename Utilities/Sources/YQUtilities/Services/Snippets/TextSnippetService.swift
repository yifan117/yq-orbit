// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Unify trigger dispatch and stream Unicode key events through the expansion gate.

import AppKit
import AudioToolbox
import Carbon.HIToolbox
import CoreGraphics

/// Text snippets: typing a trigger replaces it with its expansion, with
/// {{date}}, {{time}}, {{datetime}} and {{clipboard}} filled in. The key tap,
/// the observers and the snippet cache only exist while the feature is on;
/// off means nothing lives. Requires Accessibility (the tap).
final class TextSnippetService {
    static let shared = TextSnippetService()

    /// Marks our own synthetic events so the tap never re-processes them.
    private static let syntheticMarker = OwnKeyEvent.textSnippetMarker

    // The tap callback and its mutable text state live off the main thread so
    // demanding foreground apps cannot turn a main-thread stall into queued
    // keyboard input for the whole session.
    private let tapLifecycleLock = NSLock()
    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var shouldStopTapThread = false
    private var pendingTapRestart = false
    private var activationObserver: NSObjectProtocol?
    private let inputLock = NSLock()
    private var buffer = ""
    private var libraryVisible = false
    private var commandBarVisible = false
    /// Registered once when the preferences change, so no expansion pays
    /// for the file read. nil means no sound plays.
    private var expansionSound: AlertSound?
    /// Split by expansion mode at load time; the tap callback only scans.
    private var immediateSnippets: [TextSnippet] = []
    private var delimiterSnippets: [TextSnippet] = []

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    var isRunning: Bool { tapLifecycleLock.withLock { tap != nil } }

    func syncWithPreferences() {
        let enabled = AppFeature.textSnippets.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.textSnippetsEnabled)
        reloadSnippets()
        let hasWork = inputLock.withLock {
            !(immediateSnippets.isEmpty && delimiterSnippets.isEmpty)
        }
        syncExpansionSound(featureEnabled: enabled)
        if SessionActivitySupport.tapShouldRun(featureWanted: enabled && hasWork,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            let libraryIsVisible = SnippetLibraryService.shared.isVisible
            let commandBarIsVisible = AppFeature.commandBar.isAvailable
                && CommandBarService.shared.isVisible
            inputLock.withLock {
                libraryVisible = libraryIsVisible
                commandBarVisible = commandBarIsVisible
            }
            start()
        } else {
            stop()
        }
    }

    /// Plays the sound an expansion would play, for the picker's preview.
    /// Plays the retained one, so the preview cannot demonstrate a sound
    /// other than the one that will fire; it resolves for itself only
    /// when nothing is retained, which is when the feature is off.
    func previewExpansionSound() {
        let retained = inputLock.withLock { expansionSound }
        (retained ?? Self.preferredExpansionSound())?.play()
    }

    /// The sound the stored preference resolves to. Both the preview and
    /// the armed sound come through here, so they cannot disagree about
    /// which name wins when the stored one is not available.
    private static func preferredExpansionSound() -> AlertSound? {
        TextSnippetSupport.resolvedSoundName(
            stored: UserDefaults.standard.string(forKey: DefaultsKey.snippetSoundName))
            .flatMap { AlertSound(name: $0) }
    }

    /// Picks up a change to the sound preferences on their own. The picker
    /// fires on every arrow-key move through the list, and going through
    /// syncWithPreferences would reload every snippet and tear down and
    /// rebuild the event tap each time.
    ///
    /// `featureEnabled` is whether text snippets are on at all. Passed in
    /// by syncWithPreferences, which has already worked it out, so the two
    /// cannot answer that question differently.
    func syncExpansionSound(featureEnabled: Bool? = nil) {
        let featureOn = featureEnabled ?? (AppFeature.textSnippets.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.textSnippetsEnabled))
        let soundEnabled = featureOn
            && UserDefaults.standard.bool(forKey: DefaultsKey.snippetSoundEnabled)
        let sound = soundEnabled ? Self.preferredExpansionSound() : nil
        inputLock.withLock { expansionSound = sound }
    }

    func suspend() { stop() }

    func setLibraryVisible(_ visible: Bool) {
        inputLock.withLock {
            libraryVisible = visible
            if visible { buffer = "" }
        }
    }

    func setCommandBarVisible(_ visible: Bool) {
        inputLock.withLock {
            commandBarVisible = visible
            if visible { buffer = "" }
        }
    }

    /// Reloads the stored snippets; called by the settings page after edits.
    private func reloadSnippets() {
        let all = TextSnippetSupport.decode(
            UserDefaults.standard.data(forKey: DefaultsKey.textSnippets))
        inputLock.withLock {
            immediateSnippets = all.filter { $0.enabled && $0.expansion == .immediate }
            delimiterSnippets = all.filter { $0.enabled && $0.expansion == .afterDelimiter }
        }
    }

    private func start() {
        let thread = tapLifecycleLock.withLock { () -> Thread? in
            if tapThread != nil {
                if shouldStopTapThread { pendingTapRestart = true }
                return nil
            }
            shouldStopTapThread = false
            pendingTapRestart = false
            let thread = Thread { [weak self] in self?.runEventTap() }
            thread.name = "YQUtilities Text Expansion"
            thread.qualityOfService = .userInteractive
            tapThread = thread
            return thread
        }
        thread?.start()
    }

    private func stop() {
        let snapshot = tapLifecycleLock.withLock {
            () -> (runLoop: CFRunLoop?, tap: CFMachPort?, threadExists: Bool) in
            shouldStopTapThread = true
            pendingTapRestart = false
            return (tapRunLoop, tap, tapThread != nil)
        }
        if let tap = snapshot.tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoop = snapshot.runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        } else if !snapshot.threadExists {
            tapLifecycleLock.withLock {
                shouldStopTapThread = false
                tapThread = nil
            }
        }
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        resetBuffer()
    }

    private func runEventTap() {
        autoreleasepool {
            let loop = CFRunLoopGetCurrent()
            let stopping = tapLifecycleLock.withLock {
                tapRunLoop = loop
                return shouldStopTapThread
            }
            // A failed registration must not start a retry loop. A stop
            // racing startup can still carry a pending preference restart.
            var allowRestart = true
            defer {
                let requested = clearEventTapThread()
                if requested && allowRestart { startOnMain() }
            }
            guard !stopping else { return }

            let inputs: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown]
            let callback: CGEventTapCallBack = { _, type, event, context in
                guard let context else { return .passUnretained(event) }
                let owner = Unmanaged<TextSnippetService>.fromOpaque(context).takeUnretainedValue()
                return owner.handle(type: type, event: event)
            }
            guard let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: inputs.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) },
                callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                allowRestart = false
                return
            }

            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            tapLifecycleLock.withLock { tap = port }
            CFRunLoopAddSource(loop, source, .commonModes)
            defer {
                CGEvent.tapEnable(tap: port, enable: false)
                CFRunLoopRemoveSource(loop, source, .commonModes)
                CFMachPortInvalidate(port)
            }
            CGEvent.tapEnable(tap: port, enable: true)
            DispatchQueue.main.async { [weak self] in self?.tapDidStart(port) }
            guard !tapLifecycleLock.withLock({ shouldStopTapThread }) else { return }
            CFRunLoopRun()
        }
    }

    private func clearEventTapThread() -> Bool {
        tapLifecycleLock.withLock {
            let shouldRestart = pendingTapRestart
            tap = nil
            tapRunLoop = nil
            tapThread = nil
            shouldStopTapThread = false
            pendingTapRestart = false
            return shouldRestart
        }
    }

    private func startOnMain() {
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    private func tapDidStart(_ startedTap: CFMachPort) {
        let active = tapLifecycleLock.withLock {
            tap === startedTap && !shouldStopTapThread
        }
        guard active, activationObserver == nil else { return }
        // Switching apps invalidates whatever was half-typed there.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            // Not when the Accessibility Keyboard itself comes forward: pressing
            // one of its keys is typing into the app you were already in, so the
            // buffer has to survive it. Otherwise this clears what the mouse-down
            // branch above just took care to keep.
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == AssistiveKeyboard.bundleID {
                return
            }
            self?.resetBuffer()
        }
    }

    private func resetBuffer() {
        inputLock.withLock { buffer = "" }
    }

    // MARK: - Tap

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // stop() switches the tap off itself, and that is reported here
            // like a disable by the system. A stop under way has nothing to
            // recover: syncing would start the tap again under a suspend().
            let currentTap = tapLifecycleLock.withLock { shouldStopTapThread ? nil : tap }
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let currentTap {
                CGEvent.tapEnable(tap: currentTap, enable: true)
            } else if currentTap != nil {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return Unmanaged.passUnretained(event)
        }
        // Clicks move the caret somewhere unknown; the half-typed trigger is
        // no longer where the deletes would land. A click on the Accessibility
        // Keyboard is the exception: there the mouse is how a key is pressed,
        // so the click types a character and leaves the caret alone. Window
        // enumeration is skipped when the keyboard is not running.
        if type == .leftMouseDown || type == .rightMouseDown {
            if !AssistiveKeyboard.ownsPoint(event.location) { resetBuffer() }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        // Never react to our own synthetic typing.
        guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticMarker else {
            return Unmanaged.passUnretained(event)
        }
        // Keep sensitive input, panel edits and command chords out of the buffer.
        if IsSecureEventInputEnabled() || inputLock.withLock({ libraryVisible || commandBarVisible })
            || !event.flags.intersection([.maskCommand, .maskControl]).isEmpty {
            resetBuffer()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch keyCode {
        case kVK_Delete:
            inputLock.withLock {
                if !buffer.isEmpty { buffer.removeLast() }
            }
            return Unmanaged.passUnretained(event)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Escape,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete:
            resetBuffer()
            return Unmanaged.passUnretained(event)
        default:
            break
        }

        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &characters)
        guard length > 0 else { return Unmanaged.passUnretained(event) }
        let typed = String(utf16CodeUnits: characters, count: length)

        let delimiter = typed.first.map { TextSnippetSupport.delimiters.contains($0) } ?? false
        typealias Match = (snippet: TextSnippet, deleteCount: Int, typedTrigger: String)
        let match: Match? = inputLock.withLock {
            if delimiter {
                defer { buffer = "" }
                return TextSnippetSupport.expansionMatch(buffer: buffer, expansion: .afterDelimiter,
                                                         snippets: delimiterSnippets, swallowed: "")
            }
            buffer = TextSnippetSupport.bufferAppending(buffer, typed: typed)
            guard let hit = TextSnippetSupport.expansionMatch(buffer: buffer, expansion: .immediate,
                                                             snippets: immediateSnippets, swallowed: typed)
            else { return nil }
            buffer = ""
            return hit
        }
        guard let match else { return Unmanaged.passUnretained(event) }
        // A delimiter belongs after the replacement. Only an immediate
        // trigger needs the original modifiers to replay a failed last key.
        let code = CGKeyCode(keyCode)
        let handled = expand(match.snippet, deleteCount: match.deleteCount, typedTrigger: match.typedTrigger,
                             trailingKeyCode: delimiter ? code : nil, trailingFlags: delimiter ? event.flags : [],
                             trailingText: delimiter ? typed : "", failureKeyCode: code,
                             failureFlags: delimiter ? [] : event.flags)
        return handled ? nil : Unmanaged.passUnretained(event)
    }

    // MARK: - Expansion

    @discardableResult
    private func expand(_ snippet: TextSnippet,
                        deleteCount: Int,
                        typedTrigger: String,
                        trailingKeyCode: CGKeyCode?,
                        trailingFlags: CGEventFlags,
                        trailingText: String,
                        failureKeyCode: CGKeyCode?,
                        failureFlags: CGEventFlags = []) -> Bool {
        enum Target {
            case panel(ObjectIdentifier)
            case application(NSRunningApplication)

            static var keyWindow: ObjectIdentifier? {
                MainActor.assumeIsolated { NSApp.keyWindow.map(ObjectIdentifier.init) }
            }

            // A nonactivating panel takes precedence over the frontmost app.
            init?() {
                if let window = Self.keyWindow {
                    self = .panel(window)
                } else if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier > 0 {
                    self = .application(app)
                } else {
                    return nil
                }
            }

            func validate() -> (valid: Bool, pid: pid_t?) {
                switch self {
                case .panel(let window):
                    return (Self.keyWindow == window, nil)
                case .application(let app):
                    guard Self.keyWindow == nil else { return (false, nil) }
                    let current = NSWorkspace.shared.frontmostApplication
                    return (current == app, current?.processIdentifier)
                }
            }
        }

        let cue = expansionSoundCue()
        let template = snippet.replacement
        func post(pending: () -> Bool, commit: () -> Bool) -> Bool {
            // Pin both identities before a promised clipboard read can yield.
            guard pending(), let target = Target(),
                  let port = tapLifecycleLock.withLock({ tap }), pending() else { return false }

            var clipboard: String?
            if TextSnippetSupport.needsClipboard(template) {
                clipboard = NSPasteboard.general.string(forType: .string)
            }
            guard pending() else { return false }
            let text = TextSnippetSupport.expand(template, date: Date(), clipboard: clipboard)
            return Self.postExpansion(
                deleteCount: deleteCount, typedTrigger: typedTrigger, text: text,
                trailingKeyCode: trailingKeyCode, trailingFlags: trailingFlags, trailingText: trailingText,
                failureKeyCode: failureKeyCode, failureFlags: failureFlags,
                destination: {
                    let live = self.tapLifecycleLock.withLock {
                        self.tap === port && !self.shouldStopTapThread
                    }
                    guard live, SessionActivity.shared.isActive, !IsSecureEventInputEnabled()
                    else { return (false, nil) }
                    return target.validate()
                },
                pending: pending, commit: commit, didExpand: cue)
        }

        // On the tap thread the gate owns the verdict, even if delivery
        // outlasts the callback. Only the first irreversible edit claims it.
        guard Thread.isMainThread else {
            return MainThreadGate.mainQueue.runDeciding { pending, decide in
                _ = post(pending: pending, commit: { decide(true) })
            }
        }
        return post(pending: { true }, commit: { true })
    }

    /// Hung off the replacement going out rather than off `postExpansion`'s
    /// return value: a transient paste reports success as soon as it reaches
    /// the pasteboard lane, so its return cannot tell a paste that went out
    /// from one that failed open to typing. It also keeps the sound behind
    /// the paste instead of ahead of it, since the shortcut waits for the
    /// modifiers to come up.
    ///
    /// Nil when no sound is retained, which is when the feature is off.
    private func expansionSoundCue() -> (() -> Void)? {
        guard let sound = inputLock.withLock({ expansionSound }) else { return nil }
        return {
            // Async because the typed path calls this while the tap callback
            // may still be blocked on the main queue, and asking the sound
            // server to play is a round trip that must not sit inside the
            // window macOS disables the tap for.
            DispatchQueue.main.async { sound.play() }
        }
    }

    /// Whether one of this app's windows takes the keys. A panel that never
    /// activates the app, like the island's scratchpad, is key while the app
    /// behind it stays frontmost, and that app's field is not where the
    /// backspaces land. AppKit is read on the main thread, where both
    /// expansion paths post their backspaces; anywhere else counts as ours,
    /// so no other app is asked.
    private static var ownWindowIsKey: Bool {
        guard Thread.isMainThread else { return true }
        return MainActor.assumeIsolated { NSApp.keyWindow != nil }
    }

    /// Also the snippet library's insertion path (deleteCount 0): one typing
    /// routine, one synthetic marker, one set of quirks. `typedTrigger` is
    /// the text the `deleteCount` backspaces clear.
    @discardableResult
    static func postExpansion(deleteCount: Int,
                              typedTrigger: String,
                              text: String,
                              trailingKeyCode: CGKeyCode?,
                              trailingFlags: CGEventFlags,
                              trailingText: String = "",
                              failureKeyCode: CGKeyCode? = nil,
                              failureFlags: CGEventFlags = [],
                              destination: (() -> (valid: Bool, pid: pid_t?))? = nil,
                              pending: () -> Bool = { true },
                              commit: () -> Bool = { true },
                              didExpand: (() -> Void)? = nil) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = syntheticMarker

        func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) -> CGEvent? {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            return event
        }
        func postKey(_ code: CGKeyCode, flags: CGEventFlags = [], allowed: () -> Bool = { true }) {
            guard let press = key(code, down: true, flags: flags), allowed() else { return }
            press.post(tap: .cghidEventTap)
            key(code, down: false, flags: flags)?.post(tap: .cghidEventTap)
        }

        // Prepare the first pair before accepting a deferred paste. The pair
        // must be usable before any irreversible edit is made.
        let delete = CGKeyCode(kVK_Delete)
        var firstPair: [CGEvent] = []
        if deleteCount > 0 {
            guard let press = key(delete, down: true, flags: []),
                  let release = key(delete, down: false, flags: []), pending() else { return false }
            firstPair = [press, release]
        }

        func deletionCount(pid: pid_t?) -> Int {
            guard let pid, let focus = SelectedTextReader.focusedTextSelection(processID: pid, timeout: 0.15)
            else { return deleteCount }
            return TextSnippetSupport.triggerDeleteCount(deleteCount, typed: typedTrigger,
                                                         focusedSelection: (focus.range, focus.textLength)) {
                focus.text(in: $0)
            }
        }

        func erase(admit: () -> Bool) -> Bool {
            let target = destination?()
            guard target?.valid != false else { return false }
            if firstPair.isEmpty { return true }
            var pid = target?.pid
            if target == nil && !ownWindowIsKey {
                pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            }
            let total = deletionCount(pid: pid)
            // Accessibility can take us past the deadline. Commit exactly
            // once, after measurement and just before the first Delete.
            guard admit() else { return false }
            for event in firstPair { event.post(tap: .cghidEventTap) }
            for _ in 1..<total { postKey(delete) }
            return true
        }

        if TextSnippetSupport.requiresPaste(text) {
            let payload = TextSnippetSupport.pastePayload(text: text, trailingText: trailingText)
            func fallbackLabel() -> String? {
                guard trailingKeyCode == nil, let failureKeyCode else { return nil }
                return GlobalShortcut.layoutKeyLabel(for: Int64(failureKeyCode), usesCommand: false,
                                                     usesShift: failureFlags.contains(.maskShift),
                                                     capsLockOn: failureFlags.contains(.maskAlphaShift))
            }
            let label = fallbackLabel()
            guard destination?().valid != false else { return false }
            // Plain-text paste on Command-V would take this paste for a press
            // of its own shortcut, with the trigger already erased.
            var releasedPlainPaste = false
            return TransientPaste.shared.paste(
                payload,
                admit: commit,
                prepareShortcut: {
                    if !firstPair.isEmpty {
                        let timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                        for event in firstPair { event.timestamp = timestamp }
                    }
                    return erase(admit: { true })
                },
                willPostShortcut: {
                    releasedPlainPaste = PastePlainService.shared.releaseForStandardPaste()
                },
                didPostShortcut: {
                    if releasedPlainPaste { PastePlainService.shared.syncWithPreferences() }
                    didExpand?()
                },
                didFail: {
                    guard let failureKeyCode else { return }
                    postKey(failureKeyCode, flags: failureFlags) {
                        fallbackLabel() == label && destination?().valid != false
                    }
                }
            )
        }

        var unclaimed = deleteCount == 0
        if deleteCount > 0 {
            guard erase(admit: commit) else { return false }
        } else if text.isEmpty {
            guard destination?().valid != false, commit() else { return false }
        }

        // Pack whole scalars into 20-unit events. Keep memory bounded even
        // when the replacement contains a long clipboard variable.
        func send(_ units: [UInt16]) -> Bool {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else {
                    if unclaimed && down { return false }
                    continue
                }
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                if unclaimed && down {
                    guard destination?().valid != false, commit() else { return false }
                    unclaimed = false
                }
                event.post(tap: .cghidEventTap)
            }
            return true
        }
        var chunk: [UInt16] = []
        chunk.reserveCapacity(20)
        for scalar in text.unicodeScalars {
            let units = scalar.utf16
            if chunk.count + units.count > 20 {
                guard send(chunk) else { return false }
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(contentsOf: units)
        }
        if !chunk.isEmpty && !send(chunk) { return false }

        if let trailingKeyCode {
            postKey(trailingKeyCode, flags: trailingFlags)
        }
        didExpand?()
        return true
    }
}

/// One alert sound file registered with the system sound server, so it
/// plays the way the Mac's own alert sounds do: through the sound effects
/// output device, at the alert volume, with the screen flash Accessibility
/// can ask for in place of a sound. NSSound would play it on the default
/// output device at the main volume, ignoring all three.
private final class AlertSound {
    private let soundID: SystemSoundID

    init?(name: String) {
        var soundID: SystemSoundID = 0
        let url = TextSnippetSupport.soundFileURL(for: name) as CFURL
        guard AudioServicesCreateSystemSoundID(url, &soundID) == noErr else { return nil }
        self.soundID = soundID
    }

    deinit {
        AudioServicesDisposeSystemSoundID(soundID)
    }

    func play() {
        // The completion holds this instance until playback ends, so a
        // preview that resolved its own sound is not disposed mid-note.
        AudioServicesPlayAlertSoundWithCompletion(soundID) { withExtendedLifetime(self) {} }
    }
}
