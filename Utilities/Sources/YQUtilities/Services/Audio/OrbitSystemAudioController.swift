import Combine
import CoreAudio
import Foundation

private enum OrbitSystemAudioPIDs {
    static let lock = NSLock()
    static var values = Set<pid_t>()
    static func contains(_ pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return values.contains(pid) }
    static func insert(_ pid: pid_t) { lock.lock(); values.insert(pid); lock.unlock() }
    static func remove(_ pid: pid_t) { lock.lock(); values.remove(pid); lock.unlock() }
}

/// The app never taps its own mix globally. A separate instance of the same
/// signed executable excludes only itself, so parent per-app renders remain
/// in the final output-device mix. Pipe EOF restores original audio on exit.
@MainActor final class OrbitSystemAudioController: ObservableObject {
    static let shared = OrbitSystemAudioController()
    @Published private(set) var running = false
    @Published private(set) var status = ""
    @Published private(set) var peak: Float = 0
    @Published private(set) var rms: Float = 0
    @Published private(set) var processingGain: Float = 1
    private let preferences: UserDefaults
    private var active = false
    private var settings = OrbitAudioEffectSettings()
    private var audioUnits = [OrbitAudioUnitSetting]()
    private var suppliedGroup: OrbitAudioGroupRoute?
    private var volumes: [String: Double] = [:]
    private var unmutedVolumes: [String: Double] = [:]
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var applied: OrbitSystemAudioConfiguration?
    private var refresh: DispatchWorkItem?
    private var token = UUID()
    private let ioQueue = DispatchQueue(label: "com.yqsoftware.orbit.system-audio.pipe", qos: .userInitiated)
    private let observationQueue = DispatchQueue(label: "com.yqsoftware.orbit.system-audio.devices", qos: .utility)
    private var observations: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var notification: NSObjectProtocol?
    nonisolated static func isWorkerPID(_ pid: pid_t) -> Bool { OrbitSystemAudioPIDs.contains(pid) }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        if let data = preferences.data(forKey: "orbitSoftwareOutputVolumes"), data.count <= 131072,
           let saved = try? JSONDecoder().decode([String: Double].self, from: data) {
            volumes = saved.filter { !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.isFinite && (0...1).contains($0.value) }
        }
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var property = OrbitSystemAudioHAL.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async { self?.sync() }
            }
            if AudioObjectAddPropertyListenerBlock(OrbitSystemAudioHAL.system, &property, observationQueue, block) == noErr {
                observations.append((property, block))
            }
        }
        notification = NotificationCenter.default.addObserver(forName: .orbitAudioGroupsChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
    }

    func configure(settings: OrbitAudioEffectSettings, audioUnits: [OrbitAudioUnitSetting], groupRoute: OrbitAudioGroupRoute? = nil) {
        guard settings.isValid, audioUnits.count <= 8, audioUnits.allSatisfy(\.isValid), groupRoute?.isValid != false else {
            status = OrbitSystemAudioError.invalidConfiguration.localizedDescription; return
        }
        active = true
        self.settings = settings; self.audioUnits = audioUnits; suppliedGroup = groupRoute
        sync()
    }

    /// Coalesces slider/device updates. Hardware access and child pipe writes
    /// run off main; only the small control snapshot is made on the UI thread.
    func sync() {
        guard active else { return }
        refresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.apply() }
        refresh = work; DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    func softwareVolume(uid: String) -> Double? {
        guard !AppVolumeMixer.shared.soundSourceRunning else { return nil }
        if let stored = volumes[uid] { return stored }
        // Use the mixer's asynchronously refreshed hardware snapshot. A UI
        // read or media-key gesture must never synchronously query the HAL.
        let mixer = AppVolumeMixer.shared
        guard !uid.isEmpty,uid == mixer.currentOutputDeviceUID,mixer.systemOutputVolume == nil,
              uid != AirPlayRouteManager.airPlaySentinelUID,!mixer.outputIsMonitorSpeakers else { return nil }
        return 1
    }

    func setSoftwareVolume(uid: String, volume: Double) throws {
        guard !AppVolumeMixer.shared.soundSourceRunning else { throw OrbitSystemAudioError.unavailable }
        guard !uid.isEmpty, uid.count <= 1024, uid != AirPlayRouteManager.airPlaySentinelUID,
              volume.isFinite, (0...1).contains(volume), volumes[uid] != nil || volumes.count < 512 else {
            throw OrbitSystemAudioError.invalidConfiguration
        }
        if volume == 0,let current = volumes[uid],current > 0 { unmutedVolumes[uid] = current }
        if volume > 0 { unmutedVolumes[uid] = volume }
        active = true
        volumes[uid] = volume
        if let data = try? JSONEncoder().encode(volumes) { preferences.set(data, forKey: "orbitSoftwareOutputVolumes") }
        sync()
    }

    func applySoftwareKey(uid: String,action: OrbitSoftwareVolumeKeys.Action,step: Double) throws {
        guard AppVolumeMixer.shared.currentOutputDeviceUID == uid,let value = softwareVolume(uid: uid) else { throw OrbitSystemAudioError.unavailable }
        switch action {
        case .up:try setSoftwareVolume(uid: uid,volume: min(1,value+step))
        case .down:try setSoftwareVolume(uid: uid,volume: max(0,value-step))
        case .mute:try setSoftwareVolume(uid: uid,volume: value > 0 ? 0 : (unmutedVolumes[uid] ?? 1))
        }
    }
    func showUnit(_ id: UUID) {
        guard running,let input,var data = try? JSONEncoder().encode(OrbitSystemAudioCommand(showUnit: id)) else { return }
        data.append(10);let packet = data
        ioQueue.async { try? input.write(contentsOf: packet) }
    }

    func stop(deactivate: Bool = true) {
        if deactivate { active = false }
        refresh?.cancel(); refresh = nil; token = UUID(); applied = nil
        let oldProcess = process, oldInput = input, oldOutput = output
        process = nil; input = nil; output = nil
        oldOutput?.readabilityHandler = nil
        running = false; peak = 0; rms = 0; processingGain = 1
        // Closing stdin causes the worker to synchronously stop reading its
        // muted tap. A bounded kill is a fallback for wedged third-party code.
        ioQueue.async { try? oldInput?.close(); try? oldOutput?.close() }
        if let oldProcess {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                if oldProcess.isRunning { oldProcess.terminate() }
            }
        }
    }

    private func apply() {
        guard active, !AppVolumeMixer.shared.soundSourceRunning else { return }
        guard #available(macOS 14.4, *), let uid = OrbitSystemAudioHAL.defaultUID() else {
            stop(deactivate: false); status = "System audio processing requires macOS 14.4 or later and an available output."; return
        }
        let group = OrbitAudioGroupRoutes.route(forUID: uid) ?? (suppliedGroup?.uid == uid ? suppliedGroup : nil)
        let next = OrbitSystemAudioConfiguration(targetUID: uid, settings: settings, audioUnits: audioUnits,
            volume: volumes[uid] ?? 1, groupRoute: group)
        guard next.isValid else { stop(deactivate: false); status = OrbitSystemAudioError.invalidConfiguration.localizedDescription; return }
        guard next.requiresEngine else { stop(deactivate: false); status = ""; return }
        if let applied, applied == next, process?.isRunning == true { return }
        // A structural rebuild runs in a fresh worker: one bad plug-in cannot
        // strand old taps or an old worker's isolated host resources.
        if let applied, !next.hasSameStructure(as: applied) { stop(deactivate: false) }
        if process?.isRunning != true { launch() }
        guard let input, let data = try? JSONEncoder().encode(OrbitSystemAudioCommand(configuration: next)),
              data.count <= OrbitSystemAudioLineDecoder.maximumBytes else {
            stop(deactivate: false); status = OrbitSystemAudioError.invalidConfiguration.localizedDescription; return
        }
        applied = next
        let currentToken = token
        ioQueue.async { [weak self] in
            do { var line = data; line.append(10); try input.write(contentsOf: line) }
            catch { DispatchQueue.main.async { guard let self, self.token == currentToken else { return }; self.stop(deactivate: false); self.status = "System audio processing stopped. Original audio has been restored." } }
        }
    }

    private func launch() {
        guard let executable = Bundle.main.executableURL else { status = "Orbit’s audio worker could not be found."; return }
        let child = Process(), stdin = Pipe(), stdout = Pipe()
        child.executableURL = executable; child.arguments = ["--orbit-global-audio-worker"]
        child.standardInput = stdin; child.standardOutput = stdout; child.standardError = FileHandle.nullDevice
        let currentToken = UUID(); token = currentToken
        let decoder = OrbitSystemAudioStatusReader { [weak self] value in
            DispatchQueue.main.async {
                guard let self, self.token == currentToken else { return }
                if let unit = value.unitState {
                    OrbitAudioUnitRack.shared.receiveCapturedState(unit.id,data: unit.preset)
                    self.audioUnits = OrbitAudioUnitRack.shared.settings(sourceID: "*")
                    self.applied?.audioUnits = self.audioUnits
                    return
                }
                self.running = value.kind == "running"
                self.status = value.message ?? ""
                self.peak = value.peak.isFinite ? value.peak : 0; self.rms = value.rms.isFinite ? value.rms : 0
                self.processingGain = value.processingGain.isFinite ? value.processingGain : 1
            }
        }
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            decoder.consume(data)
        }
        child.terminationHandler = { [weak self] child in
            OrbitSystemAudioPIDs.remove(child.processIdentifier)
            DispatchQueue.main.async {
                guard let self, self.token == currentToken else { return }
                self.running = false; self.applied = nil; self.process = nil
                self.output?.readabilityHandler = nil; try? self.input?.close(); try? self.output?.close()
                self.input = nil; self.output = nil; self.peak = 0; self.rms = 0
                if child.terminationStatus == 77 { self.status = OrbitAudioWorkerTrustError.untrusted.localizedDescription }
                else if child.terminationStatus != 0 && (self.status.isEmpty || self.status.hasPrefix("Starting") || self.status.hasPrefix("Preparing")) { self.status = "System processing stopped. Original audio has been restored." }
            }
        }
        do {
            try OrbitAudioWorkerTrust.verifyWorker(executable,identifier: Bundle.main.bundleIdentifier ?? "com.yqsoftware.utilities")
            try child.run(); OrbitSystemAudioPIDs.insert(child.processIdentifier)
            process = child; input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading
            // No parent keeps an extra read end alive after child exit.
            try? stdin.fileHandleForReading.close(); try? stdout.fileHandleForWriting.close()
            status = "Starting system audio processing…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self,self.token == currentToken,!self.running,self.process?.isRunning == true else { return }
                self.stop();self.status = "System audio did not start. Original audio is unchanged. Check system-audio permission before trying again."
            }
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            status = "System audio processing could not start."
        }
    }
}

/// FileHandle delivers a serial stream, but retain an explicit lock because
/// its callback contract does not promise a particular dispatch queue.
private final class OrbitSystemAudioStatusReader: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let receive: (OrbitSystemAudioStatus) -> Void
    init(_ receive: @escaping (OrbitSystemAudioStatus) -> Void) { self.receive = receive }
    func consume(_ bytes: Data) {
        lock.lock(); defer { lock.unlock() }
        guard pending.count + bytes.count <= 4*1024*1024 else { pending.removeAll(); return }
        pending.append(bytes)
        while let index = pending.firstIndex(of: 10) {
            let line = pending[..<index]; pending.removeSubrange(...index)
            if let value = try? JSONDecoder().decode(OrbitSystemAudioStatus.self, from: line) { receive(value) }
        }
    }
}
