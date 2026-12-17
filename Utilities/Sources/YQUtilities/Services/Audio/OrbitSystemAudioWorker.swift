import AppKit
import AudioToolbox
import CoreAudio
import CoreAudioTapCompat
import Darwin
import Foundation

@available(macOS 14.4, *)
enum OrbitSystemAudioWorker {
    static func run() -> Int32 {
        signal(SIGPIPE,SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let service = OrbitSystemAudioWorkerService()
        service.readCommands()
        app.run()
        return 0
    }
}

@available(macOS 14.4, *)
private final class OrbitSystemAudioWorkerService {
    private let queue = DispatchQueue(label: "orbit.system-audio.worker",qos: .userInitiated)
    private var engine: OrbitSystemAudioEngine?
    private var configuration: OrbitSystemAudioConfiguration?
    private var timer: DispatchSourceTimer?
    private var decoder = OrbitSystemAudioLineDecoder()
    func readCommands() {
        MainActor.assumeIsolated {
        OrbitAudioUnitRack.shared.workerPresetChanged = { [weak self] id,data in
            self?.queue.async {
                guard let self,let index = self.configuration?.audioUnits.firstIndex(where: { $0.id == id }) else { return }
                self.configuration?.audioUnits[index].preset = data
                self.configuration?.audioUnits[index].parameters = [:]
                let value = OrbitSystemAudioStatus(kind: "running",unitState: .init(id: id,preset: data))
                if var message = try? JSONEncoder().encode(value) { message.append(10);try? FileHandle.standardOutput.write(contentsOf: message) }
            }
        }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                var bytes = [UInt8](repeating: 0,count: 16384)
                let count = Darwin.read(STDIN_FILENO,&bytes,bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { self.queue.async { self.finish() };return }
                let data = Data(bytes.prefix(count))
                self.queue.async {
                    do {
                        try self.decoder.feed(data) { line in
                            let command = try JSONDecoder().decode(OrbitSystemAudioCommand.self,from: line)
                            if command.stop { self.finish();return }
                            if let id = command.showUnit {
                                DispatchQueue.main.async { OrbitAudioUnitRack.shared.showCustomUI(id) };return
                            }
                            guard let config = command.configuration,config.isValid else { throw OrbitSystemAudioError.invalidConfiguration }
                            self.apply(config)
                        }
                    } catch { self.report("error",error.localizedDescription);self.finish(code: 1) }
                }
            }
        }
    }
    private func apply(_ next: OrbitSystemAudioConfiguration) {
        guard next.requiresEngine else { finish();return }
        if let current = configuration,current.hasSameStructure(as: next),let engine {
            engine.update(next);configuration = next;return
        }
        engine?.stop();engine = nil;configuration = nil
        do {
            report("starting","Preparing system audio processing…")
            let engine = try OrbitSystemAudioEngine(configuration: next) { [weak self] in
                self?.queue.async {
                    guard let self,let current = self.configuration else { return }
                    self.engine?.stop();self.engine = nil;self.configuration = nil;self.apply(current)
                }
            }
            self.engine = engine;configuration = next
            if timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(),repeating: .milliseconds(100))
                timer.setEventHandler { [weak self] in self?.publishMeter() };timer.resume();self.timer = timer
            }
            report("running",nil)
        } catch { report("error",error.localizedDescription);finish(code: 1) }
    }
    private func publishMeter() {
        guard let engine else { return }
        if engine.layoutFault.value != 0 { report("error","The audio layout changed. Original audio has been restored.");finish(code: 1);return }
        report("running",engine.meter.pluginFailed.value != 0 ? "An Audio Unit failed. That effect is bypassed to keep audio playing." : nil,peak: engine.meter.peak.value,rms: engine.meter.rms.value,gain: engine.meter.reduction.value)
    }
    private func report(_ kind: String,_ message: String?,peak: Float = 0,rms: Float = 0,gain: Float = 1) {
        let status = OrbitSystemAudioStatus(kind: kind,targetUID: configuration?.targetUID,message: message,
            peak: peak,rms: rms,processingGain: gain)
        if var data = try? JSONEncoder().encode(status) { data.append(10);try? FileHandle.standardOutput.write(contentsOf: data) }
    }
    private func finish(code: Int32 = 0) {
        timer?.cancel();timer = nil;engine?.stop();engine = nil;exit(code)
    }
}

/// Captures exactly one output stream, excluding only this process. Its own
/// re-render is never recaptured, while the parent mixer's output is included.
@available(macOS 14.4, *)
private final class OrbitSystemAudioEngine {
    let meter = OrbitAudioMeter()
    let layoutFault = OrbitAudioAtomicFloat(0)
    private var pipeline: OrbitAudioPreparedPipeline?
    private let mailbox: OrbitAudioEffectMailbox
    private let volume = OrbitAudioAtomicFloat(1)
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var ioProc: AudioDeviceIOProcID?
    private var listeners: [(AudioObjectID,AudioObjectPropertyAddress,AudioObjectPropertyListenerBlock)] = []
    private let listenerQueue = DispatchQueue(label: "orbit.system-audio.format",qos: .utility)
    private(set) var sampleRate: Double = 48000
    init(configuration config: OrbitSystemAudioConfiguration,onFormatChange: @escaping () -> Void) throws {
        mailbox = OrbitAudioEffectMailbox(config.settings);volume.value = Float(config.volume)
        do {
            guard config.isValid,let device = OrbitSystemAudioHAL.device(uid: config.targetUID) else { throw OrbitSystemAudioError.unavailable }
            var pid = getpid(),own: AudioObjectID = 0,size = UInt32(MemoryLayout<AudioObjectID>.size)
            var address = OrbitSystemAudioHAL.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
            guard AudioObjectGetPropertyData(OrbitSystemAudioHAL.system,&address,UInt32(MemoryLayout<pid_t>.size),&pid,&size,&own) == noErr,own != 0 else { throw OrbitSystemAudioError.unavailable }
            guard let uuid = createPrivateAudioTap(.deviceStreamGlobalExcluding,processes: [NSNumber(value: own)],
                deviceUID: config.targetUID,name: "Orbit System Audio",muteBehavior: .mutedWhenTapped,id: &tap) else { throw OrbitSystemAudioError.denied }
            guard let asbd = OrbitSystemAudioHAL.read(tap,kAudioTapPropertyFormat,initial: AudioStreamBasicDescription()),
                  let format = MixerTapFormat(asbd,allowNonInterleaved: true),format.channels <= 64 else { throw OrbitSystemAudioError.unsupportedOutput }
            sampleRate = format.sampleRate
            let group = config.groupRoute
            var description: [String:Any] = [kAudioAggregateDeviceNameKey:"Orbit System Audio",
                kAudioAggregateDeviceUIDKey:UUID().uuidString,kAudioAggregateDeviceIsPrivateKey:true,
                kAudioAggregateDeviceMainSubDeviceKey:config.targetUID,
                kAudioAggregateDeviceSubDeviceListKey:[[kAudioSubDeviceUIDKey:config.targetUID]],
                kAudioAggregateDeviceTapListKey:[[kAudioSubTapUIDKey:uuid.uuidString,kAudioSubTapDriftCompensationKey:true]],
                kAudioAggregateDeviceTapAutoStartKey:true]
            if let group {
                description[kAudioAggregateDeviceMainSubDeviceKey] = group.destinations[0].uid
                description[kAudioAggregateDeviceSubDeviceListKey] = group.subdevices
                description[kAudioAggregateDeviceIsStackedKey] = true
            }
            let create = AudioHardwareCreateAggregateDevice(description as CFDictionary,&aggregate)
            guard create == noErr,aggregate != 0 else { throw OrbitSystemAudioError.coreAudio(create) }
            let channels = group == nil ? format.channels : 2
            let context = OrbitAudioProcessingContext(mailbox: mailbox,meter: meter,
                signature: .init(units: config.settings.bypass ? [] : config.audioUnits,group: group,order: config.settings.processingOrder),streamID: "orbit-system-output")
            let pipeline = try OrbitAudioPreparedPipeline(context: context,sampleRate: sampleRate,channels: channels)
            self.pipeline = pipeline
            guard let inputLayout = OrbitSystemAudioHAL.inputLayout(aggregate),
                  let scratch = OrbitSystemAudioScratch(channels: format.channels,inputLayout: inputLayout,
                    planar: asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0) else { throw OrbitSystemAudioError.unsupportedOutput }
            let fault = layoutFault
            let scalar = volume,applied = MixerRender.AppliedGain(),limiter = OrbitSystemAudioLimiter(channels: max(channels,group?.totalChannels ?? channels),rate: sampleRate)
            let planar = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            let result = AudioDeviceCreateIOProcIDWithBlock(&ioProc,aggregate,nil) { now,input,_,output,_ in
                let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),outputs = UnsafeMutableAudioBufferListPointer(output)
                guard let source = scratch.copyTap(inputs,channels: format.channels,planar: planar) else {
                    if !scratch.matchesLayout(inputs) { fault.value = 1 }
                    MixerRender.silence(outputs);return
                }
                if group != nil {
                    _ = pipeline.renderGroup(source: source,into: outputs,gain: scalar.value,rampingFrom: applied,timestamp: now.pointee)
                } else {
                    let frames = MixerRender.render(source: source,into: outputs,gain: scalar.value,rampingFrom: applied)
                    if frames > 0 { pipeline.process(outputs,frames: frames,timestamp: now.pointee);limiter.process(outputs,frames: frames) }
                }
            }
            guard result == noErr,let ioProc else { throw OrbitSystemAudioError.coreAudio(result) }
            let start = AudioDeviceStart(aggregate,ioProc)
            guard start == noErr else { throw OrbitSystemAudioError.coreAudio(start) }
            for selector in [kAudioDevicePropertyNominalSampleRate,kAudioDevicePropertyDeviceIsAlive,kAudioDevicePropertyStreamConfiguration] {
                var property = OrbitSystemAudioHAL.address(selector,scope: selector == kAudioDevicePropertyStreamConfiguration ? kAudioDevicePropertyScopeOutput : kAudioObjectPropertyScopeGlobal)
                let block: AudioObjectPropertyListenerBlock = { _,_ in onFormatChange() }
                if AudioObjectAddPropertyListenerBlock(device,&property,listenerQueue,block) == noErr { listeners.append((device,property,block)) }
            }
        } catch { stop();throw error }
    }
    func update(_ config: OrbitSystemAudioConfiguration) { mailbox.publish(config.settings);volume.value = Float(config.volume);pipeline?.updateUnits(config.audioUnits) }
    func stop() {
        for (device,var address,block) in listeners { AudioObjectRemovePropertyListenerBlock(device,&address,listenerQueue,block) };listeners.removeAll()
        if let ioProc,aggregate != 0 { AudioDeviceStop(aggregate,ioProc);AudioDeviceDestroyIOProcID(aggregate,ioProc) }
        ioProc = nil
        pipeline = nil
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate);aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap);tap = 0 }
    }
    deinit { stop() }
}

private final class OrbitSystemAudioLimiter {
    private let limiter: BoostLookaheadBufferListLimiter
    private var fallback = BoostBufferListLimiter()
    private let release: Float
    init(channels: Int,rate: Double) { limiter = .init(channelCapacity: channels);release = BoostLimiter.release(sampleRate: rate) }
    func process(_ buffers: UnsafeMutableAudioBufferListPointer,frames: Int) {
        if !limiter.process(buffers,frames: frames,release: release) { fallback.process(buffers,frames: frames,release: release) }
    }
}
