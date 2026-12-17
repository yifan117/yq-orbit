import AudioToolbox
import CoreAudio
import Foundation

/// Per-engine ownership. Everything is allocated on its build queue and
/// retained until Core Audio has stopped invoking the engine callback.
final class OrbitAudioPreparedPipeline {
    static let maximumFrames = OrbitSystemAudioScratch.maximumFrames
    let signature: OrbitAudioProcessingSignature
    private let meter: OrbitAudioMeter
    private let meterProcessor: OrbitAudioEffectProcessor
    private enum Stage { case builtIn(OrbitAudioEffectProcessor),unit(UUID,OrbitAudioUnitChain) }
    private let stages: [Stage]
    private let scratch: UnsafeMutablePointer<Float>
    private let storage: UnsafeMutablePointer<AudioBufferList>
    private let channels: Int
    private var scratchLimiter = BoostBufferListLimiter()
    private let release: Float
    private var fanout: OrbitAudioGroupAirPlayFanout?
    init(context: OrbitAudioProcessingContext, sampleRate: Double, channels: Int) throws {
        guard channels > 0, channels <= 64 else { throw OrbitSystemAudioError.unsupportedOutput }
        guard context.signature.units.count <= 8,Set(context.signature.units.map(\.id)).count == context.signature.units.count else { throw OrbitSystemAudioError.invalidConfiguration }
        if let group = context.signature.group, !group.isValid { throw OrbitSystemAudioError.invalidConfiguration }
        signature = context.signature; self.channels = channels
        meter = context.meter
        meterProcessor = OrbitAudioEffectProcessor(mailbox: context.mailbox,sampleRate: sampleRate,channelCapacity: channels,meter: context.meter,stages: [])
        guard OrbitAudioEffectOrder.valid(context.signature.order) else { throw OrbitSystemAudioError.invalidConfiguration }
        stages = try OrbitAudioEffectOrder.resolve(context.signature.order,units: context.signature.units.map(\.id)).map { id in
            let builtIns: [String:OrbitAudioBuiltInStage] = ["equalizer":.equalizer,"headphones":.headphones,"boost":.boost,"stereo":.stereo]
            if let kind = builtIns[id] {
                return .builtIn(OrbitAudioEffectProcessor(mailbox: context.mailbox,sampleRate: sampleRate,channelCapacity: channels,stages: kind,recordsMeter: false))
            }
            guard let setting = context.signature.units.first(where: { "unit:"+$0.id.uuidString == id }) else { throw OrbitSystemAudioError.invalidConfiguration }
            return .unit(setting.id,try OrbitAudioUnitChain(settings: [setting],sampleRate: sampleRate,channels: channels,maximumFrames: Self.maximumFrames))
        }
        scratch = .allocate(capacity: Self.maximumFrames*channels);scratch.initialize(repeating: 0,count: Self.maximumFrames*channels)
        storage = .allocate(capacity: 1)
        storage.initialize(to: AudioBufferList(mNumberBuffers: 1,mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
            mDataByteSize: UInt32(Self.maximumFrames*channels*4),mData: scratch)))
        release = BoostLimiter.release(sampleRate: sampleRate)
        if let group = signature.group, group.airPlayGain != nil {
            fanout = OrbitAudioGroupAirPlayFanout(streamID: context.streamID,route: group,sampleRate: sampleRate)
            guard fanout != nil else { throw OrbitSystemAudioError.unavailable }
        }
    }
    func updateUnits(_ settings: [OrbitAudioUnitSetting]) {
        for stage in stages {
            if case .unit(let id,let unit) = stage,let setting = settings.first(where: { $0.id == id }) { unit.update([setting]) }
        }
    }
    func process(_ buffers: UnsafeMutableAudioBufferListPointer,frames: Int,timestamp: AudioTimeStamp) {
        var healthy = true
        for stage in stages {
            switch stage {
            case .builtIn(let processor): processor.process(buffers,frames: frames)
            case .unit(_,let unit): if !unit.process(buffers,frames: frames,timestamp: timestamp) { healthy = false }
            }
        }
        meterProcessor.process(buffers,frames: frames)
        meter.pluginFailed.value = healthy ? 0 : 1
    }
    /// Returns borrowed storage valid only until the next callback. It can
    /// feed AirPlay and hardware from the same processed, limited block.
    func prepare(source: AudioBuffer,gain: Float,rampingFrom: MixerRender.AppliedGain,timestamp: AudioTimeStamp) -> AudioBuffer? {
        let frames = MixerRender.frames(bytes: source.mDataByteSize,channels: source.mNumberChannels)
        guard frames > 0, frames <= Self.maximumFrames else { return nil }
        storage.pointee.mBuffers.mDataByteSize = UInt32(frames*channels*4)
        let list = UnsafeMutableAudioBufferListPointer(storage)
        let rendered = MixerRender.render(source: source,into: list,gain: gain,rampingFrom: rampingFrom)
        guard rendered > 0 else { return nil }
        process(list,frames: rendered,timestamp: timestamp)
        scratchLimiter.process(list,frames: rendered,release: release)
        return list[0]
    }
    @discardableResult func renderGroup(source: AudioBuffer,into output: UnsafeMutableAudioBufferListPointer,
                                        gain: Float,rampingFrom: MixerRender.AppliedGain,timestamp: AudioTimeStamp) -> Int {
        guard let group = signature.group,let buffer = prepare(source: source,gain: gain,rampingFrom: rampingFrom,timestamp: timestamp) else {
            MixerRender.silence(output);return 0
        }
        let frames = OrbitAudioGroupRender.render(source: buffer,into: output,route: group,validated: true)
        if frames > 0 { fanout?.write(buffer,gain: 1) }
        return frames
    }
    func stop() { fanout?.stop();fanout = nil }
    deinit { stop();storage.deinitialize(count: 1);storage.deallocate();scratch.deallocate() }
}
