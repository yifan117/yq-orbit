import AudioToolbox
import CoreAudio
import Foundation

enum OrbitAudioControlHAL {
    struct OutputLevel { let volume: Double?; let muted: Bool? }
    private static func volumeProperties(_ device: AudioObjectID) -> [AudioObjectPropertyAddress] {
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume,kAudioDevicePropertyVolumeScalar] {
            var main = AudioObjectPropertyAddress(mSelector: selector,mScope: kAudioDevicePropertyScopeOutput,mElement: kAudioObjectPropertyElementMain)
            if AudioObjectHasProperty(device,&main) { return [main] }
        }
        return [1,2].compactMap { channel in
            var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,mScope: kAudioDevicePropertyScopeOutput,mElement: UInt32(channel))
            return AudioObjectHasProperty(device,&property) ? property : nil
        }
    }
    static func outputLevel(_ uid: String) -> OutputLevel {
        guard let id = device(uid) else { return .init(volume: nil,muted: nil) }
        let properties = volumeProperties(id)
        let values: [Double] = properties.compactMap { original in
            var property = original,value: Float32 = 0,size: UInt32 = 4,writable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(id,&property,&writable) == noErr,writable.boolValue,
                AudioObjectGetPropertyData(id,&property,0,nil,&size,&value) == noErr,value.isFinite,(0...1).contains(value) else { return nil }
            return Double(value)
        }
        var muteProperty = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,mScope: kAudioDevicePropertyScopeOutput,mElement: kAudioObjectPropertyElementMain)
        var mute: UInt32 = 0,size: UInt32 = 4
        let muted = AudioObjectGetPropertyData(id,&muteProperty,0,nil,&size,&mute) == noErr ? mute != 0 : nil
        return .init(volume: !values.isEmpty && values.count == properties.count ? values.reduce(0,+)/Double(values.count) : nil,muted: muted)
    }
    static func setSoundLevel(uid: String,volume: Double) throws {
        guard volume.isFinite,(0...1).contains(volume),let id = device(uid) else { throw OrbitAudioControlError.invalid }
        var selected = address(kAudioHardwarePropertyDefaultSystemOutputDevice),current: AudioObjectID = 0,size: UInt32 = 4
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&selected,0,nil,&size,&current) == noErr,current == id else { throw OrbitAudioControlError.unavailable }
        let properties = volumeProperties(id)
        guard !properties.isEmpty else { throw OrbitAudioControlError.unsupported }
        for var property in properties {
            var writable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(id,&property,&writable) == noErr,writable.boolValue else { throw OrbitAudioControlError.unsupported }
        }
        for var property in properties {
            var level = Float32(volume)
            guard AudioObjectSetPropertyData(id,&property,0,nil,4,&level) == noErr else { throw OrbitAudioControlError.refused }
        }
        var muteProperty = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,mScope: kAudioDevicePropertyScopeOutput,mElement: kAudioObjectPropertyElementMain)
        var writable = DarwinBoolean(false)
        if AudioObjectIsPropertySettable(id,&muteProperty,&writable) == noErr,writable.boolValue {
            var muted: UInt32 = volume <= 0.0001 ? 1 : 0
            guard AudioObjectSetPropertyData(id,&muteProperty,0,nil,4,&muted) == noErr else { throw OrbitAudioControlError.refused }
        }
        guard let confirmed = outputLevel(uid).volume,abs(confirmed-volume) <= 0.02 else { throw OrbitAudioControlError.refused }
    }
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    static func device(_ uid: String) -> AudioObjectID? {
        var property = address(kAudioHardwarePropertyDevices), bytes: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system,&property,0,nil,&bytes) == noErr, bytes <= 1_048_576 else { return nil }
        var ids = [AudioObjectID](repeating: 0,count: Int(bytes)/4)
        guard AudioObjectGetPropertyData(system,&property,0,nil,&bytes,&ids) == noErr else { return nil }
        return ids.first { object in
            var p = address(kAudioDevicePropertyDeviceUID), value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(object,&p,0,nil,&size,&value) == noErr else { return false }
            return value?.takeRetainedValue() as String? == uid
        }
    }
    static func rates(_ uid: String) -> (current: Double?, available: [Double]) {
        guard let id = device(uid) else { return (nil,[]) }
        var property = address(kAudioDevicePropertyNominalSampleRate), value: Double = 0, bytes: UInt32 = 8
        let current = AudioObjectGetPropertyData(id,&property,0,nil,&bytes,&value) == noErr && value.isFinite && value > 0 ? value : nil
        property = address(kAudioDevicePropertyAvailableNominalSampleRates);bytes = 0
        guard AudioObjectGetPropertyDataSize(id,&property,0,nil,&bytes) == noErr, bytes > 0, bytes <= 65536,
              Int(bytes) % MemoryLayout<AudioValueRange>.size == 0 else { return (current,[]) }
        var ranges = [AudioValueRange](repeating: .init(),count: Int(bytes)/MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id,&property,0,nil,&bytes,&ranges) == noErr else { return (current,[]) }
        var choices = [8000.0,11025,16000,22050,32000,44100,48000,88200,96000,176400,192000,352800,384000,768000]
        choices += ranges.filter { $0.mMinimum == $0.mMaximum }.map(\.mMinimum)
        if let current { choices.append(current) }
        let valid = Set(choices.filter { candidate in
            candidate.isFinite && candidate >= 8000 && candidate <= 768000
            && ranges.contains { $0.mMinimum.isFinite && $0.mMaximum.isFinite && $0.mMinimum <= $0.mMaximum && ($0.mMinimum...$0.mMaximum).contains(candidate) }
        })
        return (current,valid.sorted())
    }
    /// A final owned restore cannot depend on a mixer queue that is being
    /// torn down. Recheck both default device and zero level on the HAL queue.
    static func restoreOwnedSilence(uid: String,input: Bool,volume: Double) {
        guard volume.isFinite,(0...1).contains(volume),let id = device(uid) else { return }
        var currentProperty = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var current: AudioObjectID = 0,size: UInt32 = 4
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&currentProperty,0,nil,&size,&current) == noErr,current == id else { return }
        let scope = input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume,kAudioDevicePropertyVolumeScalar] {
            var property = AudioObjectPropertyAddress(mSelector: selector,mScope: scope,mElement: kAudioObjectPropertyElementMain)
            var writable = DarwinBoolean(false),level: Float32 = -1;size = 4
            guard AudioObjectIsPropertySettable(id,&property,&writable) == noErr,writable.boolValue,
                  AudioObjectGetPropertyData(id,&property,0,nil,&size,&level) == noErr,level.isFinite,abs(level) < 0.0001 else { continue }
            var target = Float32(volume)
            _ = AudioObjectSetPropertyData(id,&property,0,nil,4,&target)
            return
        }
    }
    static func setRate(_ uid: String, _ rate: Double) throws {
        guard rate.isFinite, rates(uid).available.contains(rate), let id = device(uid) else { throw OrbitAudioControlError.unavailable }
        var p = address(kAudioDevicePropertyNominalSampleRate), writable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(id,&p,&writable) == noErr, writable.boolValue else { throw OrbitAudioControlError.unsupported }
        var rate = rate
        guard AudioObjectSetPropertyData(id,&p,0,nil,8,&rate) == noErr else { throw OrbitAudioControlError.refused }
        let readback = rates(uid).current
        guard let readback, abs(readback-rate) < 1 else { throw OrbitAudioControlError.refused }
    }
}

enum OrbitAudioControlError: LocalizedError {
    case unavailable, unsupported, refused, invalid, disabled
    var errorDescription: String? {
        switch self {
        case .unavailable: return "A required audio device or application is unavailable."
        case .unsupported: return "This hardware does not expose that control."
        case .refused: return "The audio device did not confirm the requested change."
        case .invalid: return "The audio configuration is invalid or too large."
        case .disabled: return "Enable Orbit’s audio mixer before applying audio automation."
        }
    }
}
