import AppKit
import AudioToolbox
import AVFoundation
import Darwin

struct OrbitAudioUnitDescriptor: Codable, Identifiable, Hashable {
    let type: UInt32
    let subtype: UInt32
    let manufacturer: UInt32
    let name: String
    let vendor: String
    var id: String { "\(type):\(subtype):\(manufacturer)" }
    var description: AudioComponentDescription {
        .init(componentType: type, componentSubType: subtype, componentManufacturer: manufacturer,
              componentFlags: 0, componentFlagsMask: 0)
    }
    var requiresLegacyWorker: Bool {
        guard manufacturer != kAudioUnitManufacturer_Apple else { return false }
        var description = self.description
        guard let component = AudioComponentFindNext(nil, &description),
              AudioComponentGetDescription(component, &description) == noErr else { return true }
        return description.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue == 0
    }
    var isValid: Bool {
        [kAudioUnitType_Effect, kAudioUnitType_MusicEffect].contains(type)
            && subtype != 0 && manufacturer != 0 && !name.isEmpty && name.count <= 512 && vendor.count <= 512
    }
}

enum OrbitAudioUnitCatalog {
    static func discover() -> [OrbitAudioUnitDescriptor] {
        let manager = AVAudioUnitComponentManager.shared()
        var seen = Set<String>()
        return [kAudioUnitType_Effect, kAudioUnitType_MusicEffect].flatMap { type in
            manager.components(matching: .init(componentType: type, componentSubType: 0,
                componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)).map { component in
                let d = component.audioComponentDescription
                return OrbitAudioUnitDescriptor(type: d.componentType, subtype: d.componentSubType,
                    manufacturer: d.componentManufacturer, name: component.name, vendor: component.manufacturerName)
            }
        }.filter { $0.isValid && seen.insert($0.id).inserted }
            .sorted { ($0.vendor, $0.name) < ($1.vendor, $1.name) }
    }
}

enum OrbitAudioUnitError: LocalizedError {
    case invalidFormat, incompatible, timedOut, unavailable, invalidPreset, oversizedPreset
    var errorDescription: String? {
        switch self {
        case .invalidFormat: return "The Audio Unit does not support this audio format."
        case .incompatible: return "This Audio Unit could not be hosted safely. It may require a compatible out-of-process extension."
        case .timedOut: return "The Audio Unit did not finish loading in time."
        case .unavailable: return "The Audio Unit is unavailable."
        case .invalidPreset: return "The preset does not match this Audio Unit or is not a valid property list."
        case .oversizedPreset: return "Audio Unit presets must be smaller than 2 MiB."
        }
    }
}

private final class OrbitAudioUnitLoadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: ((Result<AUAudioUnit, Error>) -> Void)?
    init(_ callback: @escaping (Result<AUAudioUnit, Error>) -> Void) { self.callback = callback }
    func finish(_ result: Result<AUAudioUnit, Error>) {
        lock.lock(); let callback = self.callback; self.callback = nil; lock.unlock()
        callback?(result)
    }
}

/// Prepared outside the realtime callback. Owns planar input/output storage,
/// cached pull/render blocks and one Audio Unit instance. It has exactly one
/// render caller, which must stop before releasing the instance.
final class OrbitAudioUnitInstance: @unchecked Sendable {
    let unit: AUAudioUnit
    let descriptor: OrbitAudioUnitDescriptor
    let channels: Int
    let sampleRate: Double
    let maximumFrames: Int
    private let inputStorage: UnsafeMutablePointer<Float>
    private let outputStorage: UnsafeMutablePointer<Float>
    private let inputList: UnsafeMutableAudioBufferListPointer
    private let outputList: UnsafeMutableAudioBufferListPointer
    private let render: AURenderBlock
    private var pull: AURenderPullInputBlock!
    private var currentFrames = 0
    private var samplePosition: Float64 = 0
    private var faultBits: Int32 = 0
    private var bypassBits: Int32 = 0
    var failed: Bool { lastRenderStatus != 0 }
    var lastRenderStatus: OSStatus { OSAtomicAdd32Barrier(0, &faultBits) }
    var bypassed: Bool {
        get { OSAtomicAdd32Barrier(0, &bypassBits) != 0 }
        set { OSAtomicCompareAndSwap32Barrier(newValue ? 0 : 1, newValue ? 1 : 0, &bypassBits) }
    }

    static func load(_ descriptor: OrbitAudioUnitDescriptor, sampleRate: Double, channels: Int,
                     maximumFrames: Int = 4096, timeout: TimeInterval = 10) async throws -> OrbitAudioUnitInstance {
        guard descriptor.isValid, sampleRate.isFinite, (8000...384000).contains(sampleRate),
              (1...32).contains(channels), (16...16384).contains(maximumFrames), (0.1...30).contains(timeout) else {
            throw OrbitAudioUnitError.invalidFormat
        }
        guard canLoad(descriptor) else { throw OrbitAudioUnitError.incompatible }
        let unit: AUAudioUnit = try await withCheckedThrowingContinuation { continuation in
            let gate = OrbitAudioUnitLoadGate { continuation.resume(with: $0) }
            // Apple-supplied AUv2 units are trusted OS components. Third-party
            // units must accept out-of-process hosting; never relax code signing.
            #if ORBIT_AUDIO_UNIT_WORKER
            let options: AudioComponentInstantiationOptions = []
            #else
            let options: AudioComponentInstantiationOptions = descriptor.manufacturer == kAudioUnitManufacturer_Apple ? [] : .loadOutOfProcess
            #endif
            AUAudioUnit.instantiate(with: descriptor.description, options: options) { unit, error in
                if let unit { gate.finish(.success(unit)) }
                else { gate.finish(.failure(error ?? OrbitAudioUnitError.incompatible)) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                gate.finish(.failure(OrbitAudioUnitError.timedOut))
            }
        }
        #if !ORBIT_AUDIO_UNIT_WORKER
        guard descriptor.manufacturer == kAudioUnitManufacturer_Apple || !unit.isLoadedInProcess else {
            throw OrbitAudioUnitError.incompatible
        }
        #endif
        return try OrbitAudioUnitInstance(unit: unit, descriptor: descriptor, sampleRate: sampleRate,
                                          channels: channels, maximumFrames: maximumFrames)
    }

    /// For a dedicated engine-build queue only; never call from the UI or audio callback.
    static func loadSynchronously(_ descriptor: OrbitAudioUnitDescriptor, sampleRate: Double,
                                  channels: Int, maximumFrames: Int = 4096,
                                  timeout: TimeInterval = 10) throws -> OrbitAudioUnitInstance {
        guard !Thread.isMainThread, descriptor.isValid, sampleRate.isFinite,
              (8000...384000).contains(sampleRate), (1...32).contains(channels),
              (16...16384).contains(maximumFrames), (0.1...30).contains(timeout) else {
            throw OrbitAudioUnitError.invalidFormat
        }
        guard canLoad(descriptor) else { throw OrbitAudioUnitError.incompatible }
        let done = DispatchSemaphore(value: 0)
        let result = OrbitAudioUnitSynchronousResult()
        #if ORBIT_AUDIO_UNIT_WORKER
            let options: AudioComponentInstantiationOptions = []
            #else
            let options: AudioComponentInstantiationOptions = descriptor.manufacturer == kAudioUnitManufacturer_Apple ? [] : .loadOutOfProcess
            #endif
        AUAudioUnit.instantiate(with: descriptor.description, options: options) { unit, error in
            result.store(unit.map(Result.success) ?? .failure(error ?? OrbitAudioUnitError.incompatible))
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { throw OrbitAudioUnitError.timedOut }
        let unit = try result.take().get()
        #if !ORBIT_AUDIO_UNIT_WORKER
        guard descriptor.manufacturer == kAudioUnitManufacturer_Apple || !unit.isLoadedInProcess else {
            throw OrbitAudioUnitError.incompatible
        }
        #endif
        return try OrbitAudioUnitInstance(unit: unit, descriptor: descriptor, sampleRate: sampleRate,
                                          channels: channels, maximumFrames: maximumFrames)
    }

    private static func canLoad(_ descriptor: OrbitAudioUnitDescriptor) -> Bool {
        if descriptor.manufacturer == kAudioUnitManufacturer_Apple { return true }
        #if ORBIT_AUDIO_UNIT_WORKER
        return true
        #else
        var description = descriptor.description
        guard let component = AudioComponentFindNext(nil, &description),
              AudioComponentGetDescription(component, &description) == noErr else { return false }
        return description.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue != 0
        #endif
    }

    private init(unit: AUAudioUnit, descriptor: OrbitAudioUnitDescriptor, sampleRate: Double,
                 channels: Int, maximumFrames: Int) throws {
        guard unit.inputBusses.count == 1, unit.outputBusses.count == 1,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)) else {
            throw OrbitAudioUnitError.invalidFormat
        }
        unit.maximumFramesToRender = AUAudioFrameCount(maximumFrames)
        try unit.inputBusses[0].setFormat(format)
        try unit.outputBusses[0].setFormat(format)
        try unit.allocateRenderResources()
        self.unit = unit; self.descriptor = descriptor; self.sampleRate = sampleRate
        self.channels = channels; self.maximumFrames = maximumFrames
        inputStorage = .allocate(capacity: channels * maximumFrames)
        outputStorage = .allocate(capacity: channels * maximumFrames)
        inputStorage.initialize(repeating: 0, count: channels * maximumFrames)
        outputStorage.initialize(repeating: 0, count: channels * maximumFrames)
        inputList = AudioBufferList.allocate(maximumBuffers: channels)
        outputList = AudioBufferList.allocate(maximumBuffers: channels)
        for channel in 0..<channels {
            inputList[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(maximumFrames * 4), mData: inputStorage.advanced(by: channel * maximumFrames))
            outputList[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(maximumFrames * 4), mData: outputStorage.advanced(by: channel * maximumFrames))
        }
        render = unit.renderBlock
        pull = { [unowned self] _, _, frames, bus, destination in
            guard bus == 0, Int(frames) <= self.currentFrames else { return kAudioUnitErr_TooManyFramesToProcess }
            let buffers = UnsafeMutableAudioBufferListPointer(destination)
            guard buffers.count == self.channels else { return kAudioUnitErr_FormatNotSupported }
            for channel in 0..<self.channels {
                buffers[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4,
                    mData: self.inputStorage.advanced(by: channel * self.maximumFrames))
            }
            return noErr
        }
        if let bridge = unit as? AUAudioUnitV2Bridge {
            var callback = AURenderCallbackStruct(inputProc: { context, flags, time, bus, frames, data in
                guard let data else { return kAudioUnitErr_InvalidParameter }
                let instance = Unmanaged<OrbitAudioUnitInstance>.fromOpaque(context).takeUnretainedValue()
                return instance.pull(flags, time, frames, Int(bus), data)
            }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            guard AudioUnitSetProperty(bridge.audioUnit, kAudioUnitProperty_SetRenderCallback,
                kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr else {
                throw OrbitAudioUnitError.incompatible
            }
        }
    }

    /// Leaves original audio intact on an unsupported buffer or render error.
    /// No memory allocation, locks or file/network IO on this path.
    @discardableResult func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                    timestamp: AudioTimeStamp) -> Bool {
        if bypassed { return true }
        guard !failed, frames > 0, frames <= maximumFrames else { return false }
        var totalChannels = 0
        for buffer in buffers {
            guard buffer.mData != nil, buffer.mNumberChannels > 0,
                  Int(buffer.mDataByteSize) >= frames * Int(buffer.mNumberChannels) * 4 else { return false }
            totalChannels += Int(buffer.mNumberChannels)
        }
        guard totalChannels == channels else { return false }
        var channelBase = 0
        for buffer in buffers {
            let source = buffer.mData!.assumingMemoryBound(to: Float.self)
            let count = Int(buffer.mNumberChannels)
            for channel in 0..<count {
                let target = inputStorage.advanced(by: (channelBase + channel) * maximumFrames)
                for frame in 0..<frames { target[frame] = source[frame * count + channel] }
            }
            channelBase += count
        }
        for channel in 0..<channels {
            outputList[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                mData: outputStorage.advanced(by: channel * maximumFrames))
        }
        currentFrames = frames
        var time = timestamp, flags = AudioUnitRenderActionFlags(rawValue: 0)
        time.mSampleTime = samplePosition
        time.mFlags.insert(.sampleTimeValid)
        samplePosition += Float64(frames)
        let status = render(&flags, &time, AUAudioFrameCount(frames), 0, outputList.unsafeMutablePointer, pull)
        guard status == noErr else { OSAtomicCompareAndSwap32Barrier(0, status, &faultBits); return false }
        guard outputList.count == channels else { OSAtomicCompareAndSwap32Barrier(0, 1, &faultBits); return false }
        // Reject a broken unit's non-finite samples before touching live output.
        for channel in 0..<channels {
            guard let data = outputList[channel].mData?.assumingMemoryBound(to: Float.self),
                  outputList[channel].mDataByteSize >= frames * 4 else {
                OSAtomicCompareAndSwap32Barrier(0, 1, &faultBits); return false
            }
            for frame in 0..<frames where !data[frame].isFinite {
                OSAtomicCompareAndSwap32Barrier(0, 1, &faultBits); return false
            }
        }
        channelBase = 0
        for buffer in buffers {
            let target = buffer.mData!.assumingMemoryBound(to: Float.self), count = Int(buffer.mNumberChannels)
            for channel in 0..<count {
                let source = outputList[channelBase + channel].mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames { target[frame * count + channel] = source[frame] }
            }
            channelBase += count
        }
        return true
    }
    deinit {
        unit.deallocateRenderResources()
        inputList.unsafeMutablePointer.deallocate(); outputList.unsafeMutablePointer.deallocate()
        inputStorage.deallocate(); outputStorage.deallocate()
    }
}

private final class OrbitAudioUnitSynchronousResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<AUAudioUnit, Error> = .failure(OrbitAudioUnitError.unavailable)
    func store(_ value: Result<AUAudioUnit, Error>) { lock.lock(); self.value = value; lock.unlock() }
    func take() -> Result<AUAudioUnit, Error> { lock.lock(); defer { lock.unlock() }; return value }
}
