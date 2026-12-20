import AudioToolbox
import CoreAudio
import Foundation

// Standalone fixtures for the host's default-device and HAL boundaries.
// No device enumeration, listener registration, capture or preference writes.
enum AudioDevices {
    static var output: UInt32 = 10
    static var input: UInt32 = 20
    static var outputs: [UInt32] = [10, 11, 12, 13, 14]
    static var inputs: [UInt32] = [20, 21]
    static var refused: UInt32?
    static var selections = [UInt32]()

    static func devices(_ scope: AudioObjectPropertyScope) -> [UInt32] {
        scope == kAudioDevicePropertyScopeInput ? inputs : outputs
    }
    static func address(_ key: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    }
    static func name(_ id: UInt32) -> String { "Device \(id)" }
    static func integer(_ id: UInt32, _ property: AudioObjectPropertyAddress) -> UInt32? { 10 }
    static func set(_ id: UInt32, _ property: AudioObjectPropertyAddress, _ value: UInt32) -> Bool {
        selections.append(value)
        guard value != refused else { return false }
        switch property.mSelector {
        case kAudioHardwarePropertyDefaultInputDevice: input = value
        case kAudioHardwarePropertyDefaultOutputDevice: output = value
        default: return false
        }
        return true
    }
}

extension OrbitAudioHAL {
    static var replacement: UInt32?
    static var writes = [UInt32]()
    static func string(_ id: UInt32, _ selector: AudioObjectPropertySelector) -> String? {
        id == replacement ? "replacement" : "uid-\(id)"
    }
    static func channels(_ id: UInt32, input: Bool) -> Int { id == 14 ? 65 : 2 }
    static func writable(_ id: UInt32, _ address: AudioObjectPropertyAddress) -> Bool {
        guard address.mSelector == kAudioDevicePropertyVolumeScalar,
              address.mScope == (id >= 20 ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput)
        else { return false }
        switch id {
        case 10, 20: return address.mElement == 0
        case 11, 13, 14: return address.mElement > 0
        case 12: return address.mElement == 1
        default: return false
        }
    }
    static func read<T>(_ id: UInt32, _ address: AudioObjectPropertyAddress, initial: T) -> T? {
        guard writable(id, address), !(id == 13 && address.mElement == 2) else { return nil }
        return Float32(address.mElement == 2 ? 0.75 : 0.25) as? T
    }
    static func write<T>(_ id: UInt32, _ address: AudioObjectPropertyAddress, value: T) -> Bool {
        writes.append(id)
        return writable(id, address)
    }
}

@main @MainActor struct DiscoverAudioTests {
    static func main() {
        let item = DiscoverBuiltIn.audio
        precondition(item.id == "audio" && item.title == "Audio & mic" && item.symbol == "waveform")
        precondition(item.alternative == "SoundSource")
        precondition(item.summary == "Switch devices and adjust supported levels.")
        precondition(item.details.contains("device controls only") && item.details.contains("separate, credited Utilities feature"))
        precondition(item.enableHint == "Enable adds device controls to My tools. It leaves the experimental mixer off.")
        precondition(item.sourcePath == "Sources/Orbit/AudioWorkspace.swift")
        precondition(["microphone", "input", "output", "volume"].allSatisfy(item.keywords.contains))

        let audio = OrbitAudioModel(preferences: UserDefaults(suiteName: UUID().uuidString)!)
        audio.reload()
        precondition(audio.output?.id == 10 && audio.input?.id == 20)
        precondition(AudioDevices.selections.isEmpty && OrbitAudioHAL.writes.isEmpty)
        audio.select(11, selector: kAudioHardwarePropertyDefaultOutputDevice)
        precondition(audio.output?.volume == 0.5 && audio.input?.id == 20)
        audio.volume(0.75, device: audio.output!)
        precondition(audio.output?.volume == 0.75 && OrbitAudioHAL.writes == [11, 11])
        audio.volume(0.5, device: audio.input!)
        precondition(audio.input?.volume == 0.5 && OrbitAudioHAL.writes == [11, 11, 20])
        audio.select(21, selector: kAudioHardwarePropertyDefaultInputDevice)
        precondition(audio.input?.id == 21 && audio.input?.volume == nil && audio.output?.id == 11)
        audio.volume(0.8, device: audio.input!)
        precondition(!audio.message.isEmpty && audio.input?.volume == nil)

        AudioDevices.refused = 10
        audio.select(10, selector: kAudioHardwarePropertyDefaultOutputDevice)
        precondition(audio.output?.id == 11 && !audio.message.isEmpty)
        audio.select(20, selector: kAudioHardwarePropertyDefaultOutputDevice)
        OrbitAudioHAL.replacement = 11
        audio.volume(1, device: audio.output!)
        audio.select(11, selector: kAudioHardwarePropertyDefaultOutputDevice)
        precondition(AudioDevices.selections == [11, 21, 10])
        AudioDevices.outputs.removeAll { $0 == 11 }
        audio.reload()
        precondition(audio.output == nil)
        let unsupported = audio.outputs.filter { $0.id >= 12 }
        let exposed = unsupported.filter { $0.volume != nil }.map(\.id)
        precondition(exposed.isEmpty, "Unexpected master slider for device IDs \(exposed)")
        for device in unsupported { audio.volume(0.6, device: device) }
        precondition(OrbitAudioHAL.writes == [11, 11, 20])
        let preset = OrbitAudioPreset(name: "Desk", output: "uid-13", input: nil, effects: nil,
                                      outputVolume: 0.7, inputVolume: nil, balance: nil)
        audio.apply(preset)
        precondition(audio.output?.id == 13 && audio.output?.volume == nil)
        precondition(audio.message.contains("could not be applied") && OrbitAudioHAL.writes == [11, 11, 20])
        print("Discover Audio passed: content, switching, refusal, stale IDs, disconnect and unsupported levels")
    }
}
