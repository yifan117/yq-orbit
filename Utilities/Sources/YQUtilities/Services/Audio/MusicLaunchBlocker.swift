// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Consume each media trigger once and handle tap recovery separately from key events.

import AppKit
import CoreServices

/// Blocks a new system music-app process only when a trusted media-key
/// observation explains it. Other launches are preserved, including voice,
/// automation, login and headphone commands that deliver no observable key.
/// A wireless headphone's command travels over Bluetooth to the system's
/// media service, which starts the music app itself. No key event exists to
/// observe, and nothing public tells that launch from one asked for by voice
/// or automation. Judging by the absence of a click was tried and withdrawn,
/// because it also ended launches the user had asked for.
/// Nothing runs while the option, feature or required permission is off.
final class MusicLaunchBlocker: ObservableObject {
    static let shared = MusicLaunchBlocker()

    /// The current and the legacy identifier of the system music app.
    static let blockedBundleIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]

    @Published private(set) var isMonitoring = false

    private var observers: [NSObjectProtocol] = []
    private var mediaKeyTap: CFMachPort?
    private var mediaKeyTapSource: CFRunLoopSource?
    /// One media key press produces both a will-launch and a did-launch
    /// notification; the replacement should open once, not twice.
    private var lastReplacementLaunch: TimeInterval = 0
    private var lastMediaKeyAt: TimeInterval?
    /// Only Play/Pause asks the replacement to play; the other keys open it.
    private var lastMediaKeyCode: UInt16?
    /// The launch already judged at will-launch. Did-launch for the same
    /// process arrives seconds later, once the app is up, by which time the
    /// click that started it is old enough to look like no gesture at all;
    /// judging it again would terminate a launch the user asked for.
    private var judgedLaunchPID: pid_t?

    private init() {}

    func syncWithPreferences() {
        if isEnabled, AXIsProcessTrusted() {
            start()
        } else {
            stop()
        }
    }

    private var isEnabled: Bool {
        AppFeature.musicBlock.isAvailable && UserDefaults.standard.bool(forKey: DefaultsKey.musicBlockEnabled)
    }

    private func start() {
        installMediaKeyTap()
        guard let mediaKeyTap, CGEvent.tapIsEnabled(tap: mediaKeyTap) else {
            stop()
            return
        }
        isMonitoring = true
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        // Will-launch usually wins the race before any window shows;
        // did-launch catches the rare launch that slips past it.
        observers = [NSWorkspace.willLaunchApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.handleLaunch(note)
            }
        }
    }

    func stop() {
        isMonitoring = false
        removeMediaKeyTap()
        lastMediaKeyAt = nil
        judgedLaunchPID = nil
        guard !observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers = []
    }

    private func handleLaunch(_ note: Notification) {
        if !isEnabled || !AXIsProcessTrusted() || observers.isEmpty {
            stop()
            return
        }
        guard let tap = mediaKeyTap, CGEvent.tapIsEnabled(tap: tap) else {
            lastMediaKeyAt = nil
            isMonitoring = false
            return
        }
        let entry = note.userInfo?[NSWorkspace.applicationUserInfoKey]
        guard let app = entry as? NSRunningApplication,
              let bundle = app.bundleIdentifier, Self.blockedBundleIDs.contains(bundle),
              judgedLaunchPID != app.processIdentifier else { return }

        // Claim the PID and consume its evidence before any termination
        // request, even for a deliberate launch or a failed termination.
        judgedLaunchPID = app.processIdentifier
        let observed = lastMediaKeyAt
        lastMediaKeyAt = nil
        let automatic = MusicLaunchSupport.shouldBlockLaunch(
            now: ProcessInfo.processInfo.systemUptime, lastTriggerAt: observed,
            secondsSinceUserGesture: Self.secondsSinceUserGesture)
        guard automatic, app.forceTerminate() || app.terminate() else { return }
        let play = lastMediaKeyCode == MusicLaunchSupport.playPauseKeyCode
            && UserDefaults.standard.bool(forKey: DefaultsKey.musicBlockPlayReplacement)
        openReplacementIfConfigured(startingPlayback: play)
    }

    /// Pointer buttons and ordinary keys can ask to open an app. Modifier
    /// keys are excluded because holding fn may be how a media key is sent.
    private static let userGestureEventTypes: [CGEventType] = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .keyDown,
    ]

    /// Read from the session's event state, which needs no tap and no
    /// permission.
    private static var secondsSinceUserGesture: TimeInterval {
        userGestureEventTypes.map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
    }

    private func openReplacementIfConfigured(startingPlayback: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastReplacementLaunch > 1 else { return }
        // Consume the launch window even when the configured app is unavailable.
        lastReplacementLaunch = now
        guard let destination = Self.replacementApplicationURL() else { return }

        let options = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: destination, configuration: options) { app, _ in
            // Preferences can change while Launch Services starts the player.
            guard startingPlayback && self.isEnabled else { return }
            let play = UserDefaults.standard.bool(forKey: DefaultsKey.musicBlockPlayReplacement)
            if play, let app { MusicReplacementPlayback.start(app) }
        }
    }

    private static func replacementApplicationURL() -> URL? {
        guard let path = UserDefaults.standard.string(forKey: DefaultsKey.musicBlockReplacementPath),
              !path.isEmpty else { return nil }
        let candidate = URL(fileURLWithPath: path)
        // Opening another blocked player would start a launch-and-kill loop.
        guard let id = Bundle(url: candidate)?.bundleIdentifier, !blockedBundleIDs.contains(id) else { return nil }
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private func installMediaKeyTap() {
        guard mediaKeyTap == nil, let observation = makeMediaKeyObservation() else { return }
        mediaKeyTap = observation.tap
        mediaKeyTapSource = observation.source
        CFRunLoopAddSource(CFRunLoopGetMain(), observation.source, .commonModes)
        CGEvent.tapEnable(tap: observation.tap, enable: true)
    }

    private func makeMediaKeyObservation() -> (tap: CFMachPort, source: CFRunLoopSource)? {
        let mask = CGEventMask(1) << MusicLaunchSupport.systemDefinedEventTypeRawValue
        let forward: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return .passUnretained(event) }
            let owner = Unmanaged<MusicLaunchBlocker>.fromOpaque(context).takeUnretainedValue()
            return owner.handleMediaKeyEvent(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: forward, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }
        return (tap, source)
    }

    private func removeMediaKeyTap() {
        guard let tap = mediaKeyTap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let mediaKeyTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), mediaKeyTapSource, .commonModes)
        }
        CFMachPortInvalidate(tap)
        mediaKeyTapSource = nil
        mediaKeyTap = nil
    }

    private func handleMediaKeyEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let forwarded = Unmanaged.passUnretained(event)
        guard isEnabled, AXIsProcessTrusted(), let tap = mediaKeyTap else {
            stop()
            return forwarded
        }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            lastMediaKeyAt = nil
            CGEvent.tapEnable(tap: tap, enable: true)
            isMonitoring = CGEvent.tapIsEnabled(tap: tap)
        default:
            guard CGEvent.tapIsEnabled(tap: tap) else {
                lastMediaKeyAt = nil
                isMonitoring = false
                return forwarded
            }
            guard type.rawValue == MusicLaunchSupport.systemDefinedEventTypeRawValue,
                  let key = NSEvent(cgEvent: event),
                  MusicLaunchSupport.isMusicLaunchTrigger(
                    subtype: Int(key.subtype.rawValue), data1: key.data1) else { return forwarded }
            lastMediaKeyAt = nil
            for bundle in Self.blockedBundleIDs {
                if !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
                    return forwarded
                }
            }
            lastMediaKeyAt = key.timestamp
            lastMediaKeyCode = MusicLaunchSupport.keyCode(data1: key.data1)
        }
        return forwarded
    }
}

/// Starts playback in the app opened in place of the music app. The command
/// comes from that app's own scripting dictionary, so an app that declares
/// none is only opened, as before, and the media key is never replayed.
private enum MusicReplacementPlayback {
    private static let queue = DispatchQueue(label: "com.yqsoftware.utilities.music-block.playback",
                                             qos: .userInitiated)

    static func start(_ app: NSRunningApplication) {
        guard let url = app.bundleURL,
              let command = NotchMusicAutomationCapabilities.load(bundleURL: url)?.playCommand else { return }
        let launching = !app.isFinishedLaunching
        let deadline = ProcessInfo.processInfo.systemUptime + MusicLaunchSupport.replacementLaunchTimeout
        queue.async { waitForLaunch(app, command: command, launching: launching, deadline: deadline) }
    }

    private static func waitForLaunch(_ app: NSRunningApplication,
                                      command: NotchMusicAutomationCapabilities.Event,
                                      launching: Bool, deadline: TimeInterval) {
        guard !app.isTerminated, ProcessInfo.processInfo.systemUptime < deadline else { return }
        guard app.isFinishedLaunching else {
            queue.asyncAfter(deadline: .now() + 0.1) {
                waitForLaunch(app, command: command, launching: launching, deadline: deadline)
            }
            return
        }
        // A player that just started may not take commands the moment it is up.
        let settle = launching ? MusicLaunchSupport.replacementSettleDelay : 0
        queue.asyncAfter(deadline: .now() + settle) {
            send(command, to: app, attemptsLeft: MusicLaunchSupport.playbackAttempts)
        }
    }

    private static func send(_ command: NotchMusicAutomationCapabilities.Event,
                             to app: NSRunningApplication, attemptsLeft: Int) {
        guard !app.isTerminated else { return }
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        guard let error = playbackFailure(command, target: target),
              attemptsLeft > 1, MusicLaunchSupport.playbackNeverArrived(error) else { return }
        queue.asyncAfter(deadline: .now() + 0.5) {
            send(command, to: app, attemptsLeft: attemptsLeft - 1)
        }
    }

    /// A refused permission leaves the player open. Only a definite delivery
    /// failure may be retried, since replaying a received command can pause it.
    private static func playbackFailure(_ command: NotchMusicAutomationCapabilities.Event,
                                        target: NSAppleEventDescriptor) -> Int? {
        let permission = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        guard permission == noErr else { return Int(permission) }
        let event = NSAppleEventDescriptor(eventClass: command.eventClass, eventID: command.eventID,
                                           targetDescriptor: target,
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        do {
            _ = try event.sendEvent(options: [.waitForReply, .neverInteract, .dontRecord], timeout: 2)
            return nil
        } catch {
            return (error as NSError).code
        }
    }
}
