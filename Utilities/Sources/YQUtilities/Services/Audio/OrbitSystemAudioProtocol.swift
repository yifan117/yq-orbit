import CoreAudio
import Foundation

/// Same-binary parent/worker protocol. Nothing in this protocol is accepted
/// from a network endpoint. Presets remain bounded even on the local pipe.
struct OrbitSystemAudioConfiguration: Codable, Equatable {
    var version = 1
    var targetUID: String
    var settings: OrbitAudioEffectSettings
    var audioUnits: [OrbitAudioUnitSetting]
    var volume: Double = 1
    var groupRoute: OrbitAudioGroupRoute?
    var isValid: Bool {
        version == 1 && !targetUID.isEmpty && targetUID.count <= 1024
            && targetUID != AirPlayRouteManager.airPlaySentinelUID
            && settings.isValid && audioUnits.count <= 8 && audioUnits.allSatisfy(\.isValid)
            && Set(audioUnits.map(\.id)).count == audioUnits.count
            && volume.isFinite && (0...1).contains(volume)
            && (groupRoute == nil || (groupRoute!.isValid && groupRoute!.uid == targetUID))
    }
    var requiresEngine: Bool {
        settings.requiresProcessing || settings.metering || volume != 1
            || audioUnits.contains { !$0.bypassed } || groupRoute != nil
    }
    func hasSameStructure(as other: Self) -> Bool {
        targetUID == other.targetUID && groupRoute == other.groupRoute
            && settings.processingOrder == other.settings.processingOrder
            && OrbitAudioProcessingSignature(units: audioUnits) == OrbitAudioProcessingSignature(units: other.audioUnits)
    }
}

struct OrbitSystemAudioCommand: Codable {
    var configuration: OrbitSystemAudioConfiguration?
    var stop = false
    var showUnit: UUID?
}

struct OrbitSystemAudioUnitState: Codable { var id: UUID;var preset: Data }

struct OrbitSystemAudioStatus: Codable {
    var kind: String
    var targetUID: String?
    var message: String?
    var peak: Float = 0
    var rms: Float = 0
    var processingGain: Float = 1
    var unitState: OrbitSystemAudioUnitState?
}

enum OrbitSystemAudioError: LocalizedError {
    case invalidConfiguration, lineTooLong, unsupportedOutput, denied, audioUnit, coreAudio(OSStatus), unavailable
    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "The system audio settings are invalid."
        case .lineTooLong: return "The system audio message is too large."
        case .unsupportedOutput: return "This output format cannot be processed safely. Original audio remains available."
        case .denied: return "System audio access was denied or is unavailable. Check Orbit’s system audio permission."
        case .audioUnit: return "A system Audio Unit stopped responding. Original audio has been restored."
        case .coreAudio(let status): return "Core Audio could not start system processing (\(status))."
        case .unavailable: return "The selected audio output is unavailable."
        }
    }
}

struct OrbitSystemAudioLineDecoder {
    static let maximumBytes = 24 * 1024 * 1024
    private var pending = Data()
    mutating func feed(_ bytes: Data, receive: (Data) throws -> Void) throws {
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            let count = bytes.distance(from: start, to: end)
            guard pending.count <= Self.maximumBytes - count else { throw OrbitSystemAudioError.lineTooLong }
            pending.append(contentsOf: bytes[start..<end])
            if end < bytes.endIndex {
                if !pending.isEmpty { try receive(pending) }
                pending.removeAll(keepingCapacity: true)
                start = bytes.index(after: end)
            } else { break }
        }
    }
    var hasPartialLine: Bool { !pending.isEmpty }
}

/// Control-thread HAL helpers; never called from an audio callback.
enum OrbitSystemAudioHAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: element)
    }
    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) -> T? {
        var property = address(selector, scope: scope), result = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, UnsafeMutableRawPointer($0))
        }
        return status == noErr ? result : nil
    }
    static func device(uid: String) -> AudioObjectID? {
        var property = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var qualifier = uid as CFString, result: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &qualifier) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property,
                UInt32(MemoryLayout<CFString>.size), $0, &size, &result)
        }
        return status == noErr && result != 0 ? result : nil
    }
    static func defaultUID() -> String? {
        guard let device = read(system, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(0)), device != 0,
              let uid = read(device, kAudioDevicePropertyDeviceUID, initial: "" as CFString) else { return nil }
        return uid as String
    }
    static func list(_ object: AudioObjectID, selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var property = address(selector, scope: scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr,
              size > 0, size <= 65536, size % UInt32(MemoryLayout<AudioObjectID>.size) == 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? values : []
    }
    static func inputLayout(_ device: AudioObjectID) -> [UInt32]? {
        var property = address(kAudioDevicePropertyStreamConfiguration,scope: kAudioDevicePropertyScopeInput),size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device,&property,0,nil,&size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size,size <= 65536 else { return nil }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size),alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(device,&property,0,nil,&size,memory) == noErr else { return nil }
        let list = memory.assumingMemoryBound(to: AudioBufferList.self),count = Int(list.pointee.mNumberBuffers)
        guard count > 0,count <= 128,MemoryLayout<AudioBufferList>.size+(count-1)*MemoryLayout<AudioBuffer>.stride <= size else { return nil }
        return UnsafeMutableAudioBufferListPointer(list).map(\.mNumberChannels)
    }
    static func supportsHardwareVolume(uid: String) -> Bool {
        guard let device = device(uid: uid) else { return false }
        for element in [kAudioObjectPropertyElementMain, AudioObjectPropertyElement(1), AudioObjectPropertyElement(2)] {
            var property = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: element)
            var settable = DarwinBoolean(false)
            if AudioObjectHasProperty(device, &property), AudioObjectIsPropertySettable(device, &property, &settable) == noErr, settable.boolValue { return true }
        }
        return false
    }
}
