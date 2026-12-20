// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Combine
import Foundation

// The app services compile unchanged. Preferences, device publishers and
// deadlines live only in this executable. Never register a system shortcut.
final class UserDefaults {
    static let standard = UserDefaults()
    private var values = [String: Any]()
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

enum DefaultsKey {
    static let audioPriorityOutputEnabled = "out", audioPriorityInputEnabled = "in"
    static let audioPriorityOutputUIDs = "outputs", audioPriorityInputUIDs = "inputs"
    static let audioPriorityDeviceNames = "names", soundOutputSwitcherDeviceUIDs = "cycle"
    static let soundOutputSwitcherEnabled = "enabled", soundOutputSwitcherShortcut = "key"
}

enum Defaults {
    static func sanitizedAudioPriorityUIDs(_ raw: [Any]) -> [String] { raw.compactMap { $0 as? String } }
    static func sanitizedAudioPriorityDeviceNames(_ raw: [String: Any]) -> [String: String] {
        raw.compactMapValues { $0 as? String }
    }
    static func sanitizedSoundOutputSwitcherDeviceUIDs(_ raw: [Any]) -> [String] { sanitizedAudioPriorityUIDs(raw) }
}

enum AppFeature {
    case audioPriority, soundOutputSwitcher, mixer
    var isAvailable: Bool { true }
}
enum AirPlayRouteManager { static let airPlaySentinelUID = "wireless" }
struct GlobalShortcut: Equatable {
    static let soundOutputSwitcherDefault = GlobalShortcut()
    static func saved(for key: String, fallback: Self) -> Self { fallback }
    var carbonKeyCode: UInt32 { 0 }
    var carbonModifiers: UInt32 { 0 }
}
enum SystemShortcutTakeover {
    static func claim(_ key: String, shortcut: GlobalShortcut) { fatalError("unexpected registration") }
    static func release(_ key: String) { fatalError("unexpected release") }
}

final class DispatchQueue {
    static let main = DispatchQueue()
    private var jobs: [(DispatchTime, DispatchWorkItem)] = []
    func asyncAfter(deadline: DispatchTime, execute job: DispatchWorkItem) { jobs.append((deadline, job)) }
    func async(_ action: @escaping () -> Void) { fatalError("unexpected key event") }
    func drain() {
        while !jobs.isEmpty {
            jobs.sort { $0.0 < $1.0 }
            let job = jobs.removeFirst().1
            if !job.isCancelled { job.perform() }
        }
    }
}

@propertyWrapper
final class Devices {
    private let stream = CurrentValueSubject<[Device], Never>([])
    var wrappedValue: [Device] {
        get { stream.value }
        set { stream.send(newValue) }
    }
    var projectedValue: Devices { self }
    func receive(on: DispatchQueue) -> CurrentValueSubject<[Device], Never> { stream }
}

struct Device {
    let uid: String
    var name: String { uid.uppercased() }
    let canBeDefaultOutput: Bool
    var isAirPlay: Bool { false }
    var priorityTier: MixerRoutingSupport.PriorityTier { .hardware }
    init(_ uid: String, eligible: Bool = true) { self.uid = uid; canBeDefaultOutput = eligible }
}
typealias MixerOutputDevice = Device
typealias MixerInputDevice = Device

final class AppVolumeMixer {
    static let shared = AppVolumeMixer()
    @Devices var outputDevices: [Device]
    var currentOutputDeviceUID: String? = "a"
    var writes = [String]()
    func setPriorityOutputDeviceUID(_ uid: String) { writes.append(uid); currentOutputDeviceUID = uid }
    func switchToNextSoundOutput(in ids: [String]) -> Bool { ids == ["b", "a"] }
}

final class AudioInputDeviceManager {
    static let shared = AudioInputDeviceManager()
    @Devices var inputDevices: [Device]
    var currentInputDeviceUID: String? = "mic"
    var active = false
    var writes = [String]()
    func setInputPriorityActive(_ enabled: Bool) { active = enabled }
    func setCurrentInputDeviceUID(_ uid: String) { writes.append(uid); currentInputDeviceUID = uid }
}

let mixer = AppVolumeMixer.shared
let manager = AudioInputDeviceManager.shared
let service = AudioPriorityService.shared
let clock = DispatchQueue.main
let cycle = SoundOutputSwitcher.shared
service.start()
mixer.outputDevices = [Device("a"), Device("b"), Device("x", eligible: false)]
manager.inputDevices = [Device("mic"), Device("usb")]
service.setOutputPriorityEnabled(true)
service.setInputPriorityEnabled(true)
clock.drain()
precondition(mixer.writes.isEmpty && manager.writes.isEmpty && manager.active)
precondition(service.outputPriorityUIDs == ["a", "b"])
service.setOutputPriorityUIDs(["b", "a"])
service.setInputPriorityUIDs(["usb", "mic"])
clock.drain()
precondition(mixer.writes == ["b"] && manager.writes == ["usb"])
mixer.currentOutputDeviceUID = "a"
mixer.outputDevices = []
mixer.outputDevices = [Device("a"), Device("b")]
manager.inputDevices = [Device("mic")]
clock.drain()
precondition(mixer.writes == ["b"] && manager.writes == ["usb", "mic"])
mixer.outputDevices.append(Device("new"))
mixer.currentOutputDeviceUID = "new"
clock.drain()
precondition(service.outputPriorityUIDs == ["new", "b", "a"] && mixer.writes == ["b"])
mixer.outputDevices.removeLast()
clock.drain()
precondition(mixer.writes == ["b", "b"] && service.displayName(for: "new") == "NEW")
service.removeOutputPriorityUID("new")
precondition(service.displayName(for: "new") == nil)
service.setOutputPriorityUIDs(["a", "b"])
service.stop()
clock.drain()
precondition(mixer.writes == ["b", "b"] && !manager.active)
precondition(!cycle.switchToNextOutput() && cycle.lastSwitchFailed)
cycle.setSelectedDeviceUIDs(["b", "a"])
precondition(!cycle.lastSwitchFailed && cycle.switchToNextOutput())
cycle.setSelectedDeviceUIDs([])
precondition(UserDefaults.standard.array(forKey: DefaultsKey.soundOutputSwitcherDeviceUIDs) == nil)
print("Audio priority and output cycling passed")
