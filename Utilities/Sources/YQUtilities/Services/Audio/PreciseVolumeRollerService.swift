// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate native press phases, monitor ownership and notch completion handling.

import AppKit
import Combine

/// Turns coarse hardware volume wheel bursts into macOS' fine volume step.
/// Active only while enabled and Accessibility is granted.
final class PreciseVolumeRollerService: ObservableObject {
    static let shared = PreciseVolumeRollerService()

    @Published private(set) var tapFailed = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var gate = PreciseVolumeRollerGate()
    private var keyOwnership = PreciseVolumeKeyOwnership()
    private var notchKeyGate = NotchVolumeKeyGate()
    private var nativeOutputKeysHeld: [Int32: NativeVolumeKeyPress] = [:]
    private var drainingNativeKeys = false
    private var nativeDrainWork: DispatchWorkItem?
    /// Includes presses waiting for their main-queue dispatch or native replay.
    private var pendingNotchKeys = 0
    /// Monitor volume presses this tap claimed and has not yet seen released,
    /// so their key-ups are consumed too. Main thread only: the tap runs there.
    private var monitorVolumeKeysHeld: [BrightnessSupport.VolumeKeyAction: BrightnessSupport.SpeakerTarget] = [:]
    /// Island steps bypass the system, so its volume click plays on release here.
    /// Waits for both the release and the last step's adjustment, so a failed
    /// step forwarded to macOS never plays a second click.
    private var feedback: (key: Int32, step: Int, monitorTarget: BrightnessSupport.SpeakerTarget?,
                           applied: Bool, released: Bool)?
    private var feedbackStep = 0
    private static let volumeFeedback = NSSound(
        contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff",
        byReference: true)

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    func syncWithPreferences() {
        let wanted = (AppFeature.mixer.isAvailable
            && (UserDefaults.standard.bool(forKey: DefaultsKey.preciseVolumeRollerEnabled)
                || UserDefaults.standard.bool(forKey: OrbitSoftwareVolumeKeys.preferenceKey)
                || (NotchSupport.routes(.volume) && NotchService.shared.acceptsSystemFeedback)))
            || (AppFeature.brightness.isAvailable && BrightnessService.shared.wantsMonitorVolumeKeys)
        let wasDraining = drainingNativeKeys
        drainingNativeKeys = !wanted && nativeOutputKeysHeld.values.contains { $0 != .unchanged }
        if drainingNativeKeys && !wasDraining {
            renewNativeKeyDrain()
        } else if !drainingNativeKeys {
            nativeDrainWork?.cancel()
            nativeDrainWork = nil
        }
        if SessionActivitySupport.tapShouldRun(featureWanted: wanted || drainingNativeKeys,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            start()
        } else {
            stop()
        }
    }

    func suspend() {
        stop()
    }

    /// A keyboard can disappear without releasing its volume key. While the
    /// features are off, only repeats from a held key renew this deadline.
    private func renewNativeKeyDrain() {
        nativeDrainWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.drainingNativeKeys else { return }
            self.nativeOutputKeysHeld.removeAll()
            self.syncWithPreferences()
        }
        nativeDrainWork = work
        scheduleNativeDrainExpiry(work)
    }

    private func scheduleNativeDrainExpiry(_ work: DispatchWorkItem) {
        let repeatDelay = max(NSEvent.keyRepeatDelay, NSEvent.keyRepeatInterval)
        let quietInterval = min(10, max(2, repeatDelay + 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + quietInterval, execute: work)
    }

    func stop() {
        removeTap()
        tapFailed = false
    }

    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        MainHandledTap.retire(tap, source: source)
        tap = nil
        source = nil
        gate.reset()
        notchKeyGate = NotchVolumeKeyGate()
        feedback = nil
        keyOwnership = PreciseVolumeKeyOwnership()
        nativeOutputKeysHeld.removeAll()
        drainingNativeKeys = false
        nativeDrainWork?.cancel()
        nativeDrainWork = nil
        monitorVolumeKeysHeld = [:]
    }

    private func start() {
        guard AXIsProcessTrusted() else { return stop() }
        if let tap {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        guard let port = makeVolumeTap() else {
            tapFailed = true
            return
        }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: port, enable: true)
        tapFailed = false
    }

    private func makeVolumeTap() -> CFMachPort? {
        let eventType = CleaningSystemKeyEvent.systemDefinedEventTypeRawValue
        return MainHandledTap.create(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << eventType,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<PreciseVolumeRollerService>.fromOpaque(context)
                return owner.takeUnretainedValue().handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let forwarded = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if !drainingNativeKeys, SessionActivity.shared.isActive, AXIsProcessTrusted(), let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                if drainingNativeKeys { nativeOutputKeysHeld.removeAll() }
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return forwarded
        default:
            guard type.rawValue == CleaningSystemKeyEvent.systemDefinedEventTypeRawValue,
                  let key = NSEvent(cgEvent: event), key.subtype.rawValue == 8,
                  !PreciseVolumeKeyEvents.isPosted(event) else { return forwarded }
            let owned = routeVolumeKey(key, event: event)
            if drainingNativeKeys && !nativeOutputKeysHeld.values.contains(where: { $0 != .unchanged }) {
                drainingNativeKeys = false
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return owned ? nil : forwarded
        }
    }

    private func routeVolumeKey(_ nsEvent: NSEvent, event: CGEvent) -> Bool {
        if OrbitSoftwareVolumeKeys.shared.handle(data1: nsEvent.data1,subtype: Int(nsEvent.subtype.rawValue),
            flags: event.flags,fine: UserDefaults.standard.bool(forKey: DefaultsKey.preciseVolumeRollerEnabled)) { return true }
        if routeMonitorVolume(nsEvent, flags: event.flags) {
            nativeOutputKeysHeld[Int32((nsEvent.data1 >> 16) & 0xffff)] = nil
            return true
        }
        if let consumed = routeNativeOutputKey(nsEvent, event: event) { return consumed }
        guard AppFeature.mixer.isAvailable else { return false }
        if routeNotchVolume(nsEvent, event: event) { return true }
        guard UserDefaults.standard.bool(forKey: DefaultsKey.preciseVolumeRollerEnabled),
              let volumePress = Self.volumePress(fromData1: nsEvent.data1) else {
            return false
        }

        if keyOwnership.leavesToSystem(
            keyCode: volumePress.keyCode, isDown: volumePress.isDown, isRepeat: volumePress.isRepeat,
            option: event.flags.contains(.maskAlternate),
            commandOrControl: !event.flags.isDisjoint(with: [.maskCommand, .maskControl])) {
            return false
        }

        guard volumePress.isDown else { return true }
        guard gate.accepts(volumePress.direction, at: ProcessInfo.processInfo.systemUptime) else {
            return true
        }
        Self.postFineStep(volumePress.keyCode)
        return true
    }

    /// Keep the original HID press together. Only a fresh down can choose this
    /// route; repeats and releases from the island or roller return to their owner.
    private func routeNativeOutputKey(_ nsEvent: NSEvent, event: CGEvent,
                                      at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool? {
        let code = Int32(UInt16(truncatingIfNeeded: nsEvent.data1 >> 16))
        guard let key = PreciseVolumeMediaKey(rawValue: code), key != .play,
              let phase = NativeVolumePhase(word: nsEvent.data1) else { return nil }
        let fineFlags: CGEventFlags = [.maskAlternate, .maskShift]
        switch phase {
        case .release:
            guard let owner = nativeOutputKeysHeld.removeValue(forKey: code) else { return nil }
            if owner == .fine { event.flags.formUnion(fineFlags) }
            return owner == .suppressed
        case .initial:
            nativeOutputKeysHeld[code] = nil
            guard AppFeature.mixer.isAvailable, pendingNotchKeys == 0 else { return nil }
            let precise = key.rollerDirection != nil
                && UserDefaults.standard.bool(forKey: DefaultsKey.preciseVolumeRollerEnabled)
            guard precise || (NotchSupport.routes(.volume) && NotchService.shared.showsSystemFeedback),
                  AppVolumeMixer.shared.prefersNativeOutputKey(key) else { return nil }
            let modified = !event.flags.isDisjoint(with: [.maskAlternate, .maskCommand, .maskControl])
            nativeOutputKeysHeld[code] = precise && !modified ? .fine : .unchanged
        case .repeating:
            guard let owner = nativeOutputKeysHeld[code] else { return nil }
            if drainingNativeKeys && owner != .unchanged { renewNativeKeyDrain() }
        }

        guard let owner = nativeOutputKeysHeld[code] else { return nil }
        if owner != .unchanged {
            if owner == .suppressed && drainingNativeKeys { return true }
            if let direction = key.rollerDirection, !gate.accepts(direction, at: time) {
                if phase == .initial { nativeOutputKeysHeld[code] = .suppressed }
                return true
            }
            event.flags.formUnion(fineFlags)
            // A filtered down has no native release. Each accepted repeat
            // needs its own complete pair and the real release stays here.
            if owner == .suppressed && !Self.postFineStep(code, preserving: event.flags) { return true }
        }
        if key != .mute || phase == .initial { noteNativeVolumeKey(key, flags: event.flags) }
        return owner == .suppressed
    }

    private func noteNativeVolumeKey(_ key: PreciseVolumeMediaKey, flags: CGEventFlags) {
        guard AppFeature.mixer.isAvailable, flags.isDisjoint(with: [.maskCommand, .maskControl]),
              !flags.contains(.maskAlternate) || flags.contains(.maskShift) else { return }
        if NotchSupport.routes(.volume), NotchService.shared.showsSystemFeedback {
            NotchService.shared.noteNativeVolumeKey(key)
        }
        AppVolumeMixer.shared.refreshNativeKeyLevelIfUnobserved(key)
    }

    /// Routes a volume press to the monitor the sound plays through, when macOS
    /// cannot set that output's volume. Every other press keeps its path. The
    /// tap only queues the change. All device I/O happens on the DDC queue.
    private func routeMonitorVolume(_ nsEvent: NSEvent, flags: CGEventFlags) -> Bool {
        guard let press = BrightnessSupport.volumeKeyEvent(
            subtype: Int(nsEvent.subtype.rawValue), data1: nsEvent.data1) else { return false }
        let action = press.action
        let code = Int32(UInt16(truncatingIfNeeded: nsEvent.data1 >> 16))
        let held = monitorVolumeKeysHeld[action]
        if !press.isKeyDown || !press.isRepeat { monitorVolumeKeysHeld[action] = nil }
        if !press.isKeyDown {
            guard held != nil else { return false }
            if feedback?.key == code {
                feedback?.released = true
                playFeedbackIfReady()
            }
            return true
        }
        if press.isRepeat {
            guard held != nil else { return false }
        } else if feedback?.monitorTarget != nil {
            feedback = nil
        }

        let option = flags.contains(.maskAlternate)
        let shift = flags.contains(.maskShift)
        let shortcut = !flags.isDisjoint(with: [.maskCommand, .maskControl])
        guard let fine = BrightnessSupport.volumeKeyFineness(
            option: option, shift: shift, commandOrControl: shortcut),
              BrightnessService.shared.wantsMonitorVolumeKeys,
              let output = AppVolumeMixer.shared.monitorOutput,
              action != .toggleMute || output.canToggleMute else {
            if press.isRepeat { return true }
            DispatchQueue.main.async { BrightnessService.shared.rescanForUnclaimedVolumeKey() }
            return false
        }
        let target = output.target
        if press.isRepeat && (held != target || action == .toggleMute) { return true }
        monitorVolumeKeysHeld[action] = target
        let precise = AppFeature.mixer.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.preciseVolumeRollerEnabled)
        if precise, case let .step(delta) = action {
            let now = ProcessInfo.processInfo.systemUptime
            guard gate.accepts(delta > 0 ? .up : .down, at: now) else { return true }
        }
        feedbackStep &+= 1
        let step = feedbackStep
        let click = NotchVolumeKeyGate.playsFeedback(
            setting: UserDefaults.standard.bool(forKey: "com.apple.sound.beep.feedback"), option: option, shift: shift)
        feedback = click ? (code, step, target, false, false) : nil
        DispatchQueue.main.async { [weak self] in
            self?.applyMonitorVolumeKey(action, target: target, fine: fine || precise, step: step)
        }
        return true
    }

    /// Applies a press that routeMonitorVolume claimed. Main thread only, where
    /// the mixer's monitor output and its request path live.
    private func applyMonitorVolumeKey(_ action: BrightnessSupport.VolumeKeyAction,
                                       target: BrightnessSupport.SpeakerTarget, fine: Bool, step: Int) {
        let mixer = AppVolumeMixer.shared
        func discardClick() {
            if feedback?.step == step { feedback = nil }
        }
        func landed(_ result: AppVolumeMixer.OutputKeyResult) {
            guard result == .applied, mixer.monitorOutput?.target == target else { return discardClick() }
            // Older steps can still update the display. Only the latest owns the click.
            Self.showMonitorFeedback()
            guard feedback?.step == step else { return }
            if action == .toggleMute && mixer.monitorOutput?.muted != false {
                feedback = nil
                return
            }
            feedback?.applied = true
            playFeedbackIfReady()
        }

        guard mixer.monitorOutput?.target == target else { return discardClick() }
        switch action {
        case .toggleMute:
            mixer.requestOutputMuteToggle(completion: landed)
        case let .step(direction):
            let settings = BrightnessService.shared.monitorVolumeKeySettings
            let level = { (current: Double) in
                settings.requestedLevel(from: current, direction: direction, fine: fine)
            }
            mixer.requestOutputStep(level: level, raises: direction > 0, completion: landed)
        }
    }

    /// Shows the monitor's level after a key moved it. The island takes the
    /// notice when it can; the brightness overlay is the fallback.
    private static func showMonitorFeedback() {
        if NotchService.shared.showCurrentVolume() { return }
        guard let output = AppVolumeMixer.shared.monitorOutput else { return }
        BrightnessOSD.show(displayID: output.target.displayID, level: output.volume,
                           kind: output.muted == true ? .mutedVolume : .volume)
    }

    private func routeNotchVolume(_ nsEvent: NSEvent, event: CGEvent) -> Bool {
        let code = Int32((nsEvent.data1 >> 16) & 0xffff)
        let state = (nsEvent.data1 >> 8) & 0xff
        guard let key = PreciseVolumeMediaKey(rawValue: code), key != .play else { return false }
        let mixer = AppVolumeMixer.shared
        let action = notchKeyGate.handle(
            keyCode: code, state: state, isRepeat: nsEvent.data1 & 1 != 0,
            enabled: NotchSupport.routes(.volume) && NotchService.shared.acceptsSystemFeedback,
            acceptsNewPress: NotchService.shared.showsSystemFeedback,
            hasVolume: mixer.systemOutputVolume != nil && !mixer.outputIsMonitorSpeakers,
            hasMute: mixer.systemOutputMuted != nil && !mixer.outputIsMonitorSpeakers,
            option: event.flags.contains(.maskAlternate), shift: event.flags.contains(.maskShift),
            commandOrControl: event.flags.contains(.maskCommand) || event.flags.contains(.maskControl))
        switch action {
        case .passThrough: return false
        case .consume:
            if state == 0x0b, feedback?.key == code {
                feedback?.released = true
                playFeedbackIfReady()
            }
            return true
        case .toggleMute, .step: break
        }
        let precise = UserDefaults.standard.bool(forKey: DefaultsKey.preciseVolumeRollerEnabled)
        if precise, let direction = key.rollerDirection,
           !gate.accepts(direction, at: ProcessInfo.processInfo.systemUptime) { return true }
        feedbackStep &+= 1
        let step = feedbackStep
        // Like macOS, the mute key clicks only when it unmutes. The toggle
        // follows the output's own reading, so its result decides that below.
        feedback = NotchVolumeKeyGate.playsFeedback(
            setting: UserDefaults.standard.bool(forKey: "com.apple.sound.beep.feedback"),
            option: event.flags.contains(.maskAlternate), shift: event.flags.contains(.maskShift))
            ? (code, step, nil, false, false) : nil
        let fine = precise || (event.flags.contains(.maskAlternate) && event.flags.contains(.maskShift))
        let fallback = event.copy()
        let lifetime = mixer.currentOutputControlLifetime
        // Keep one completion for both actions. A native fallback owns
        // its own click, and muting never plays the island's click.
        pendingNotchKeys += 1
        DispatchQueue.main.async { [weak self] in
            guard mixer.currentOutputControlLifetime == lifetime, !mixer.outputIsMonitorSpeakers else {
                self?.pendingNotchKeys -= 1
                return
            }
            let finish: (AppVolumeMixer.OutputKeyResult) -> Void = { [weak self] result in
                if let self, self.feedback?.step == step {
                    if result == .applied && !(key == .mute && mixer.systemOutputMuted == true) {
                        self.feedback?.applied = true
                        self.playFeedbackIfReady()
                    } else {
                        self.feedback = nil
                    }
                }
                if result == .fallback, let fallback {
                    if precise && key.rollerDirection != nil { fallback.flags.formUnion([.maskAlternate, .maskShift]) }
                    self?.noteNativeVolumeKey(key, flags: fallback.flags)
                    fallback.setIntegerValueField(.eventSourceUserData, value: PreciseVolumeKeyEvents.postedMarker)
                    fallback.post(tap: .cgSessionEventTap)
                    Self.postForwardedRelease(code, flags: fallback.flags)
                }
                self?.pendingNotchKeys -= 1
                if result == .applied { NotchService.shared.showCurrentVolume() }
            }
            switch action {
            case .toggleMute:
                mixer.requestOutputMuteToggle(completion: finish)
            case .step(let direction) where mixer.systemOutputVolume != nil:
                mixer.requestOutputStep(level: {
                    NotchSupport.volumeLevel(current: $0, direction: direction, fine: fine)
                }, completion: finish)
            default:
                finish(.fallback)
            }
        }
        return true
    }

    /// The click macOS plays after a volume change, under its "Play feedback
    /// when volume is changed" setting.
    static var volumeFeedbackEnabled: Bool {
        UserDefaults.standard.bool(forKey: "com.apple.sound.beep.feedback")
    }

    static func playVolumeFeedback(on deviceUID: String? = nil) {
        guard volumeFeedbackEnabled else { return }
        playVolumeClick(on: deviceUID)
    }

    private static func playVolumeClick(on deviceUID: String? = nil) {
        guard let sound = volumeFeedback else { return }
        sound.stop()
        sound.playbackDeviceIdentifier = deviceUID
        guard sound.playbackDeviceIdentifier == deviceUID else { return }
        sound.play()
    }

    private func playFeedbackIfReady() {
        guard let pending = feedback, pending.released && pending.applied else { return }
        let step = pending.step
        let target = pending.monitorTarget
        // Consume this step once, synchronously for local playback or after
        // confirming a monitor. A later step keeps its own pending click.
        let finish: (String?) -> Void = { [weak self] uid in
            guard let self, self.feedback?.step == step else { return }
            self.feedback = nil
            if let target {
                guard let uid, AppVolumeMixer.shared.monitorOutput?.target == target else { return }
                Self.playVolumeClick(on: uid)
            } else {
                Self.playVolumeClick()
            }
        }

        guard let target, let device = target.deviceID,
              AppVolumeMixer.shared.monitorOutput?.target == target else { return finish(nil) }
        BrightnessService.shared.confirmDefaultOutputUID(for: device, completion: finish)
    }

    private static func postForwardedRelease(_ code: Int32, flags: CGEventFlags) {
        let modifiers = UInt(flags.rawValue) & NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                      modifierFlags: NSEvent.ModifierFlags(rawValue: 0xB00 | modifiers),
                                      timestamp: 0, windowNumber: 0, context: nil,
                                      subtype: 8, data1: Int(code << 16) | 0xB00, data2: -1)?.cgEvent
        event?.setIntegerValueField(.eventSourceUserData, value: PreciseVolumeKeyEvents.postedMarker)
        event?.post(tap: .cgSessionEventTap)
    }

    private static func volumePress(fromData1 data1: Int) -> (keyCode: Int32,
                                                             direction: PreciseVolumeRollerDirection,
                                                             isDown: Bool,
                                                             isRepeat: Bool)? {
        let keyCode = Int32((data1 >> 16) & 0xffff)
        guard let mediaKey = PreciseVolumeMediaKey(rawValue: keyCode),
              let direction = mediaKey.rollerDirection else { return nil }
        let state = (data1 >> 8) & 0xff
        return (keyCode, direction, state == 0x0a, data1 & 1 != 0)
    }

    @discardableResult
    private static func postFineStep(_ keyCode: Int32, preserving flags: CGEventFlags = []) -> Bool {
        let pair = PreciseVolumeKeyEvents.fineStep(keyCode, preserving: flags)
        guard !pair.isEmpty else { return false }
        pair.forEach { $0.post(tap: .cghidEventTap) }
        return true
    }
}
