import AppKit
import AVFoundation
import Combine
import CoreAudio

/// Samples are reduced to local levels in the input callback and discarded.
/// This meter never writes audio files, sends audio, or monitors to speakers.
@MainActor final class OrbitMicrophoneMeter: ObservableObject {
    static let shared = OrbitMicrophoneMeter()
    @Published private(set) var mode: OrbitMicrophoneMode
    @Published private(set) var status = "Microphone meters are off."
    @Published private(set) var requesting = false
    let meter = OrbitAudioMeter()
    private let worker: OrbitMicrophoneMeterWorker
    private var enabled = false,visible = false,pinned = false,sleeping = false
    private var uid: String?
    private var permissionRevision = 0
    private var sleepObservers: [NSObjectProtocol] = []
    private init() {
        mode = OrbitMicrophoneMode(rawValue: UserDefaults.standard.string(forKey: "orbit.audio.microphoneMeter") ?? "") ?? .off
        worker = OrbitMicrophoneMeterWorker(meter: meter)
        worker.statusChanged = { [weak self] message in DispatchQueue.main.async { self?.status = message } }
        for event in [NSWorkspace.willSleepNotification,NSWorkspace.didWakeNotification] {
            sleepObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: event,object: nil,queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sleeping = event == NSWorkspace.willSleepNotification;self?.sync() }
            })
        }
    }
    func configure(enabled: Bool,uid: String?) { self.enabled = enabled;self.uid = uid;sync() }
    func setVisible(_ visible: Bool) { self.visible = visible;sync() }
    func setPinned(_ pinned: Bool) { self.pinned = pinned;sync() }
    /// Called only for an explicit user selection, never on startup/reopen.
    func select(_ next: OrbitMicrophoneMode) {
        permissionRevision += 1;let revision = permissionRevision
        if next == .off { mode = .off;requesting = false;persist();return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mode = next;persist()
        case .notDetermined:
            requesting = true
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self,self.permissionRevision == revision else { return }
                    self.requesting = false
                    if allowed { self.mode = next;self.persist() }
                    else { self.mode = .off;self.persist();self.status = "Microphone permission was denied. Enable it in System Settings to use input meters." }
                }
            }
        default: status = "Microphone permission is unavailable. Check Privacy & Security → Microphone in System Settings."
        }
    }
    private func persist() { UserDefaults.standard.set(mode.rawValue,forKey: "orbit.audio.microphoneMeter");sync() }
    private func sync() {
        worker.configure(mode: mode,enabled: enabled && !sleeping,visible: visible || pinned,uid: uid,
            authorized: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
    }
    func shutdown() { enabled = false;worker.stopAndWait() }
}

/// Serial control queue owns the engine and every HAL listener. No device IO,
/// IPC, UI publication or allocation runs on the input callback.
private final class OrbitMicrophoneMeterWorker: @unchecked Sendable {
    var statusChanged: ((String)->Void)?
    private let queue = DispatchQueue(label: "com.yqsoftware.orbit.microphone-meter",qos: .userInitiated)
    private let meter: OrbitAudioMeter
    private var engine: AVAudioEngine?
    private var activeUID: String?
    private var mode = OrbitMicrophoneMode.off,enabled = false,visible = false,authorized = false
    private var uid: String?
    private var listeners: [(AudioObjectID,AudioObjectPropertyAddress,AudioObjectPropertyListenerBlock)] = []
    private var refreshPending = false
    init(meter: OrbitAudioMeter) { self.meter = meter }
    func configure(mode: OrbitMicrophoneMode,enabled: Bool,visible: Bool,uid: String?,authorized: Bool) {
        queue.async {
            self.mode = mode;self.enabled = enabled;self.visible = visible;self.uid = uid;self.authorized = authorized
            self.refresh()
        }
    }
    func stopAndWait() { queue.sync { enabled = false;removeListeners();stop() } }
    private func stop() {
        engine?.inputNode.removeTap(onBus: 0);engine?.stop();engine = nil;activeUID = nil
        meter.peak.value = 0;meter.rms.value = 0
    }
    private func removeListeners() {
        for (object,var property,block) in listeners { AudioObjectRemovePropertyListenerBlock(object,&property,queue,block) }
        listeners.removeAll()
    }
    private func scheduleRefresh() {
        guard !refreshPending else { return };refreshPending = true
        queue.asyncAfter(deadline: .now()+0.05) { self.refreshPending = false;self.refresh() }
    }
    private func listen(_ object: AudioObjectID,_ selector: AudioObjectPropertySelector,scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        var property = OrbitSystemAudioHAL.address(selector,scope: scope)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _,_ in
            if selector == kAudioDevicePropertyNominalSampleRate || selector == kAudioDevicePropertyDeviceIsAlive { self?.stop() }
            self?.scheduleRefresh()
        }
        if AudioObjectAddPropertyListenerBlock(object,&property,queue,block) == noErr { listeners.append((object,property,block)) }
    }
    private func refresh() {
        removeListeners()
        guard enabled,visible,mode != .off else { stop();statusChanged?(mode == .off ? "Microphone meters are off." : "Input metering pauses while the workspace and input meter are hidden.");return }
        guard authorized,AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { stop();statusChanged?("Microphone permission is required. Choose a meter mode to allow access.");return }
        guard let uid,let device = OrbitSystemAudioHAL.device(uid: uid) else { stop();statusChanged?("The selected microphone is unavailable.");return }
        listen(OrbitSystemAudioHAL.system,kAudioHardwarePropertyDevices)
        listen(device,kAudioDevicePropertyNominalSampleRate)
        listen(device,kAudioDevicePropertyDeviceIsAlive)
        var otherRunning = false
        if #available(macOS 14.2,*) {
            listen(OrbitSystemAudioHAL.system,kAudioHardwarePropertyProcessObjectList)
            for process in OrbitSystemAudioHAL.list(OrbitSystemAudioHAL.system,selector: kAudioHardwarePropertyProcessObjectList) {
                guard let pid = OrbitSystemAudioHAL.read(process,kAudioProcessPropertyPID,initial: pid_t(0)),pid > 0,pid != getpid() else { continue }
                listen(process,kAudioProcessPropertyIsRunningInput)
                listen(process,kAudioProcessPropertyDevices,scope: kAudioObjectPropertyScopeInput)
                if OrbitSystemAudioHAL.read(process,kAudioProcessPropertyIsRunningInput,initial: UInt32(0)) == 1,
                    OrbitSystemAudioHAL.list(process,selector: kAudioProcessPropertyDevices,scope: kAudioObjectPropertyScopeInput).contains(device) { otherRunning = true }
            }
        }
        guard mode.shouldCapture(enabled: enabled,visible: visible,authorized: authorized,otherInputRunning: otherRunning) else {
            stop();statusChanged?("Passive: waiting for another app to use this microphone.");return
        }
        if engine != nil,activeUID == uid { return }
        stop()
        do {
            let candidate = AVAudioEngine(),input = candidate.inputNode
            guard let unit = input.audioUnit else { throw OrbitAudioControlError.unavailable }
            var selected = device
            guard AudioUnitSetProperty(unit,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,&selected,UInt32(MemoryLayout<AudioObjectID>.size)) == noErr else { throw OrbitAudioControlError.refused }
            let format = input.outputFormat(forBus: 0)
            guard format.commonFormat == .pcmFormatFloat32,!format.isInterleaved,format.channelCount > 0,format.channelCount <= 32,
                format.sampleRate.isFinite,(8000...384000).contains(format.sampleRate) else { throw OrbitAudioControlError.unsupported }
            let level = meter
            input.installTap(onBus: 0,bufferSize: 1024,format: format) { buffer,_ in
                guard !buffer.format.isInterleaved,let channels = buffer.floatChannelData,buffer.frameLength > 0,buffer.frameLength <= buffer.frameCapacity,buffer.frameLength <= 16384 else { return }
                let count = Int(buffer.format.channelCount),frames = Int(buffer.frameLength),stride = buffer.stride
                guard count > 0,count <= 32,stride == 1 else { return }
                var peak: Float = 0,squares: Double = 0
                for channel in 0..<count {
                    for frame in 0..<frames {
                        let raw = channels[channel][frame*stride],value = raw.isFinite ? min(64,max(-64,raw)) : 0
                        peak = max(peak,abs(value));squares += Double(value*value)
                    }
                }
                level.peak.value = peak;level.rms.value = Float(sqrt(squares/Double(count*frames)))
            }
            candidate.prepare();try candidate.start();engine = candidate;activeUID = uid
            statusChanged?(mode == .passive ? "Passive input meter: another app is using the microphone." : "Active input meter. Audio stays on this Mac and is not recorded.")
        } catch { stop();statusChanged?("Input meter could not start: "+error.localizedDescription) }
    }
}
