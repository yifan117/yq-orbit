import Foundation
import AppKit
import CoreAudioKit
import AudioToolbox
import AVFoundation
import Darwin

struct OrbitAudioUnitParameterInfo: Codable, Identifiable {
    let address: UInt64
    let name: String
    let minimum: Float
    let maximum: Float
    let value: Float
    var id: UInt64 { address }
}

struct OrbitAudioUnitFactoryPresetInfo: Codable, Identifiable {
    let number: Int
    let name: String
    var id: Int { number }
}

private struct OrbitAudioUnitWorkerConfiguration: Codable {
    var descriptor: OrbitAudioUnitDescriptor
    var sampleRate: Double
    var channels: Int
    var maximumFrames: Int
    var preset: Data?
    var parameters: [String: Float]
    var showUI = false
}
private struct OrbitAudioUnitWorkerMetadata: Codable {
    var parameters: [OrbitAudioUnitParameterInfo]
    var factoryPresets: [OrbitAudioUnitFactoryPresetInfo] = []
    var preset: Data?
    var error: String?
}
private struct OrbitAudioUnitWorkerCommand: Codable {
    var address: UInt64?
    var value: Float?
    var presetNumber: Int?
    var showUI = false
}
private enum OrbitAudioUnitWire {
    static let maximum = 4 * 1024 * 1024
    static func exact(_ fd: Int32, count: Int, deadline: TimeInterval) throws -> Data {
        guard count >= 0, count <= maximum else { throw OrbitAudioUnitError.invalidPreset }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < count {
                let remaining = deadline - Date.timeIntervalSinceReferenceDate
                guard remaining > 0 else { throw OrbitAudioUnitError.timedOut }
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let status = poll(&descriptor, 1, Int32(min(remaining * 1000, 1000)))
                if status < 0 && errno == EINTR { continue }
                guard status >= 0 else { throw OrbitAudioUnitError.unavailable }
                if status == 0 { continue }
                let readCount = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), count - offset)
                guard readCount > 0 else { throw OrbitAudioUnitError.unavailable }
                offset += readCount
            }
        }
        return data
    }
    static func read(_ fd: Int32, timeout: TimeInterval) throws -> Data {
        let deadline = Date.timeIntervalSinceReferenceDate + timeout
        let header = try exact(fd, count: 4, deadline: deadline)
        let count = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
        return try exact(fd, count: count, deadline: deadline)
    }
    static func write(_ data: Data, fd: Int32, timeout: TimeInterval = 2) throws {
        guard data.count <= maximum else { throw OrbitAudioUnitError.oversizedPreset }
        var length = UInt32(data.count).littleEndian
        var packet = withUnsafeBytes(of: &length) { Data($0) }; packet.append(data)
        let deadline = Date.timeIntervalSinceReferenceDate + timeout
        try packet.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let remaining = deadline - Date.timeIntervalSinceReferenceDate
                guard remaining > 0 else { throw OrbitAudioUnitError.timedOut }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let status = poll(&descriptor, 1, Int32(min(remaining * 1000, 1000)))
                if status < 0 && errno == EINTR { continue }
                guard status >= 0 else { throw OrbitAudioUnitError.unavailable }
                if status == 0 { continue }
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard n > 0 else { throw OrbitAudioUnitError.unavailable }; offset += n
            }
        }
    }
}

#if ORBIT_AUDIO_UNIT_WORKER
@main enum OrbitAudioUnitWorkerMain {
    static func main() {
        guard OrbitAudioWorkerTrust.acceptsParent(.audioUnit) else { exit(77) }
        signal(SIGPIPE, SIG_IGN)
        // A dedicated, signed, sandboxed helper is the only process that loads
        // legacy third-party binaries. No network or user-file access is needed.
        do {
            let configuration = try JSONDecoder().decode(OrbitAudioUnitWorkerConfiguration.self,
                from: OrbitAudioUnitWire.read(STDIN_FILENO, timeout: 15))
            let semaphore = DispatchSemaphore(value: 0)
            var prepared: Result<OrbitAudioUnitInstance, Error> = .failure(OrbitAudioUnitError.unavailable)
            DispatchQueue.global(qos: .userInitiated).async {
                do { prepared = .success(try OrbitAudioUnitInstance.loadSynchronously(configuration.descriptor,
                    sampleRate: configuration.sampleRate, channels: configuration.channels,
                    maximumFrames: configuration.maximumFrames)) }
                catch { prepared = .failure(error) }; semaphore.signal()
            }
            guard semaphore.wait(timeout: .now() + 12) == .success else { throw OrbitAudioUnitError.timedOut }
            let instance = try prepared.get()
            if let preset = configuration.preset {
                guard preset.count <= 2 * 1024 * 1024,
                    let state = try PropertyListSerialization.propertyList(from: preset, options: [], format: nil) as? [String: Any],
                    (state["type"] as? NSNumber)?.uint32Value == configuration.descriptor.type,
                    (state["subtype"] as? NSNumber)?.uint32Value == configuration.descriptor.subtype,
                    (state["manufacturer"] as? NSNumber)?.uint32Value == configuration.descriptor.manufacturer else {
                    throw OrbitAudioUnitError.invalidPreset
                }
                instance.unit.fullState = state
            }
            for (address, value) in configuration.parameters {
                if let address = UInt64(address), value.isFinite,
                   let parameter = instance.unit.parameterTree?.parameter(withAddress: address) {
                    parameter.value = min(max(value, parameter.minValue), parameter.maxValue)
                }
            }
            let parameters = (instance.unit.parameterTree?.allParameters ?? []).prefix(512).compactMap { p -> OrbitAudioUnitParameterInfo? in
                guard p.minValue.isFinite, p.maxValue.isFinite, p.value.isFinite else { return nil }
                return .init(address: p.address, name: p.displayName, minimum: p.minValue, maximum: p.maxValue, value: p.value)
            }
            var state = instance.unit.fullState ?? [:]
            state["type"] = configuration.descriptor.type; state["subtype"] = configuration.descriptor.subtype
            state["manufacturer"] = configuration.descriptor.manufacturer
            let preset = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            let factories = (instance.unit.factoryPresets ?? []).prefix(256).map { OrbitAudioUnitFactoryPresetInfo(number: $0.number,name: String($0.name.prefix(512))) }
            let metadata = OrbitAudioUnitWorkerMetadata(parameters: parameters, factoryPresets: factories, preset: preset.count <= 2 * 1024 * 1024 ? preset : nil)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            var customWindow: NSWindow?
            let showUI: () -> Void = {
                instance.unit.requestViewController { controller in
                    DispatchQueue.main.async {
                        guard let controller else { return }
                        customWindow?.close()
                        customWindow = NSWindow(contentViewController: controller)
                        customWindow?.title = configuration.descriptor.name
                        customWindow?.styleMask = [.titled, .closable, .resizable]
                        customWindow?.isReleasedWhenClosed = false
                        customWindow?.center(); customWindow?.makeKeyAndOrderFront(nil)
                        app.activate(ignoringOtherApps: true)
                    }
                }
            }
            if configuration.showUI { showUI() }
            let storage = UnsafeMutablePointer<Float>.allocate(capacity: configuration.channels * configuration.maximumFrames)
            defer { storage.deallocate() }
            let buffers = AudioBufferList.allocate(maximumBuffers: 1)
            defer { buffers.unsafeMutablePointer.deallocate() }
            let renderLoop: () throws -> Void = {
              while true {
                let input = try OrbitAudioUnitWire.read(STDIN_FILENO, timeout: 3600)
                guard input.count >= 4 else { throw OrbitAudioUnitError.invalidFormat }
                let frames = input.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
                if frames == 0 {
                    let command = try JSONDecoder().decode(OrbitAudioUnitWorkerCommand.self, from: input.dropFirst(4))
                    if let address = command.address, let value = command.value,
                       let parameter = instance.unit.parameterTree?.parameter(withAddress: address), value.isFinite {
                        instance.unit.scheduleParameterBlock(AUEventSampleTimeImmediate, 0, address,
                            min(max(value, parameter.minValue), parameter.maxValue))
                    }
                    if let number = command.presetNumber,let preset = instance.unit.factoryPresets?.first(where: { $0.number == number }) { instance.unit.currentPreset = preset }
                    if command.showUI { DispatchQueue.main.async(execute: showUI) }
                    var state = instance.unit.fullState ?? [:]
                    state["type"] = configuration.descriptor.type; state["subtype"] = configuration.descriptor.subtype
                    state["manufacturer"] = configuration.descriptor.manufacturer
                    let preset = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
                    guard preset.count <= 2 * 1024 * 1024 else { throw OrbitAudioUnitError.oversizedPreset }
                    try OrbitAudioUnitWire.write(preset, fd: STDOUT_FILENO)
                    continue
                }
                guard frames > 0, frames <= configuration.maximumFrames,
                    input.count == 4 + frames * configuration.channels * 4 else { throw OrbitAudioUnitError.invalidFormat }
                _ = input.withUnsafeBytes { bytes in
                    memcpy(storage, bytes.baseAddress!.advanced(by: 4), input.count - 4)
                }
                buffers[0] = AudioBuffer(mNumberChannels: UInt32(configuration.channels),
                    mDataByteSize: UInt32(input.count - 4), mData: storage)
                guard instance.process(buffers, frames: frames, timestamp: AudioTimeStamp()) else {
                    throw OrbitAudioUnitError.incompatible
                }
                try OrbitAudioUnitWire.write(Data(bytes: storage, count: input.count - 4), fd: STDOUT_FILENO)
              }
            }
            DispatchQueue.global(qos: .userInteractive).async {
                do { try renderLoop() } catch { Darwin.exit(1) }
            }
            // Readiness is published only after UI and render resources are
            // prepared. Returning earlier lost the first ~200 ms of effects.
            try OrbitAudioUnitWire.write(JSONEncoder().encode(metadata), fd: STDOUT_FILENO)
            app.run()
            Darwin.exit(0)
        } catch {
            // Diagnostics go only to stderr; stdout is exclusively the framed protocol.
            let metadata = OrbitAudioUnitWorkerMetadata(parameters: [], error: error.localizedDescription)
            if let data = try? JSONEncoder().encode(metadata) { try? OrbitAudioUnitWire.write(data, fd: STDOUT_FILENO) }
            Darwin.exit(1)
        }
    }
}
#else
private final class OrbitAudioUnitWorkerSlot {
    let input: UnsafeMutablePointer<Float>
    let output: UnsafeMutablePointer<Float>
    var state: Int32 = 0 // callback: 0->1; IO:1->2->3; callback:3->0
    var frames = 0
    var serial: UInt64 = 0
    init(capacity: Int) { input = .allocate(capacity: capacity); output = .allocate(capacity: capacity) }
    deinit { input.deallocate(); output.deallocate() }
}
private final class OrbitAudioUnitWorkerRequest {
    let command: OrbitAudioUnitWorkerCommand
    let done = DispatchSemaphore(value: 0)
    var response: Data?
    init(_ command: OrbitAudioUnitWorkerCommand) { self.command = command }
}
private final class OrbitAudioUnitWorkerIO: @unchecked Sendable {
    let process: Process
    let input: FileHandle
    let output: FileHandle
    let slots: [OrbitAudioUnitWorkerSlot]
    let channels: Int
    let commandLock = NSLock()
    var commands: [OrbitAudioUnitWorkerRequest] = []
    var presetObserver: ((Data) -> Void)?
    var captureCustomState = false
    private var lastPreset: Data?
    private var nextCapture: TimeInterval = 0
    var stopped: Int32 = 0
    var failed: Int32 = 0
    init(process: Process, input: FileHandle, output: FileHandle, slots: [OrbitAudioUnitWorkerSlot], channels: Int) {
        self.process = process; self.input = input; self.output = output; self.slots = slots; self.channels = channels
    }
    func run() {
        while OSAtomicAdd32Barrier(0, &stopped) == 0 {
            var worked = false
            commandLock.lock()
            let command = commands.isEmpty ? nil : commands.removeFirst()
            commandLock.unlock()
            if let command {
                do {
                    var packet = Data(repeating: 0, count: 4)
                    packet.append(try JSONEncoder().encode(command.command))
                    try OrbitAudioUnitWire.write(packet, fd: input.fileDescriptor, timeout: 1)
                    command.response = try OrbitAudioUnitWire.read(output.fileDescriptor, timeout: 1)
                    command.done.signal()
                } catch {
                    command.done.signal()
                    OSAtomicCompareAndSwap32Barrier(0, 1, &failed)
                    process.terminate(); return
                }
            }
            commandLock.lock();let captureState = captureCustomState;let observer = presetObserver;commandLock.unlock()
            if captureState,Date.timeIntervalSinceReferenceDate >= nextCapture {
                nextCapture = Date.timeIntervalSinceReferenceDate + 0.5
                do {
                    var request = Data(repeating: 0,count: 4);request.append(try JSONEncoder().encode(OrbitAudioUnitWorkerCommand()))
                    try OrbitAudioUnitWire.write(request,fd: input.fileDescriptor,timeout: 0.5)
                    let state = try OrbitAudioUnitWire.read(output.fileDescriptor,timeout: 0.5)
                    guard state.count <= 2*1024*1024 else { throw OrbitAudioUnitError.oversizedPreset }
                    if state != lastPreset { lastPreset = state;observer?(state) }
                } catch { OSAtomicCompareAndSwap32Barrier(0,1,&failed);process.terminate();return }
            }
            for slot in slots where OSAtomicCompareAndSwap32Barrier(1, 2, &slot.state) {
                worked = true
                do {
                    var frameCount = UInt32(slot.frames).littleEndian
                    var packet = withUnsafeBytes(of: &frameCount) { Data($0) }
                    packet.append(Data(bytes: slot.input, count: slot.frames * channels * 4))
                    try OrbitAudioUnitWire.write(packet, fd: input.fileDescriptor, timeout: 0.5)
                    let result = try OrbitAudioUnitWire.read(output.fileDescriptor, timeout: 0.5)
                    guard result.count == slot.frames * channels * 4 else { throw OrbitAudioUnitError.invalidFormat }
                    _ = result.withUnsafeBytes { memcpy(slot.output, $0.baseAddress!, result.count) }
                    OSAtomicCompareAndSwap32Barrier(2, 3, &slot.state)
                } catch {
                    OSAtomicCompareAndSwap32Barrier(0, 1, &failed)
                    OSAtomicCompareAndSwap32Barrier(0, 1, &stopped)
                    process.terminate(); return
                }
            }
            if !worked { usleep(250) }
        }
        if process.isRunning { process.terminate() }
    }
}

/// Legacy Audio Units run in a minimal separate helper. Only the IO thread
/// accesses pipes. The audio callback has four preallocated slots and atomic
/// state transitions; overload falls back to a one-block delayed dry signal.
final class OrbitAudioUnitRemoteInstance: @unchecked Sendable {
    let descriptor: OrbitAudioUnitDescriptor
    let parameters: [OrbitAudioUnitParameterInfo]
    let factoryPresets: [OrbitAudioUnitFactoryPresetInfo]
    let preset: Data?
    let channels: Int
    let maximumFrames: Int
    private let io: OrbitAudioUnitWorkerIO
    private let delayed: UnsafeMutablePointer<Float>
    private var delayedFrames = 0
    private var wetMix: Float = 0
    private var serial: UInt64 = 0
    private var bypassBits: Int32 = 0
    var workerPID: pid_t { io.process.processIdentifier }
    var failed: Bool { OSAtomicAdd32Barrier(0, &io.failed) != 0 }
    var bypassed: Bool {
        get { OSAtomicAdd32Barrier(0, &bypassBits) != 0 }
        set { OSAtomicCompareAndSwap32Barrier(newValue ? 0 : 1, newValue ? 1 : 0, &bypassBits) }
    }
    init(descriptor: OrbitAudioUnitDescriptor, sampleRate: Double, channels: Int, maximumFrames: Int,
         preset: Data?, parameters: [String: Float], helperURL: URL? = nil, showUI: Bool = false) throws {
        guard !Thread.isMainThread, descriptor.isValid, sampleRate.isFinite, (8000...384000).contains(sampleRate),
            (1...32).contains(channels), (16...16384).contains(maximumFrames),
            (preset?.count ?? 0) <= 2 * 1024 * 1024, parameters.count <= 512,
            parameters.allSatisfy({ UInt64($0.key) != nil && $0.value.isFinite }) else { throw OrbitAudioUnitError.invalidFormat }
        self.descriptor = descriptor; self.channels = channels; self.maximumFrames = maximumFrames
        let process = Process()
        process.executableURL = helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Orbit Audio Unit Host.app/Contents/MacOS/OrbitAudioUnitHost")
        try OrbitAudioWorkerTrust.verifyWorker(process.executableURL!,identifier: "com.yqsoftware.utilities.audio-unit-host")
        let input = Pipe(), output = Pipe()
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        try process.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFL, O_NONBLOCK)
        do {
            let configuration = OrbitAudioUnitWorkerConfiguration(descriptor: descriptor, sampleRate: sampleRate,
                channels: channels, maximumFrames: maximumFrames, preset: preset, parameters: parameters, showUI: showUI)
            try OrbitAudioUnitWire.write(JSONEncoder().encode(configuration), fd: input.fileHandleForWriting.fileDescriptor)
            let metadata = try JSONDecoder().decode(OrbitAudioUnitWorkerMetadata.self,
                from: OrbitAudioUnitWire.read(output.fileHandleForReading.fileDescriptor, timeout: 15))
            guard metadata.error == nil else { throw OrbitAudioUnitError.incompatible }
            self.parameters = metadata.parameters; self.factoryPresets = metadata.factoryPresets;self.preset = metadata.preset
        } catch { process.terminate(); throw error }
        delayed = .allocate(capacity: channels * maximumFrames)
        delayed.initialize(repeating: 0, count: channels * maximumFrames)
        let slots = (0..<4).map { _ in OrbitAudioUnitWorkerSlot(capacity: channels * maximumFrames) }
        io = OrbitAudioUnitWorkerIO(process: process, input: input.fileHandleForWriting,
            output: output.fileHandleForReading, slots: slots, channels: channels)
        let context = io
        Thread.detachNewThread { context.run() }
    }
    /// UI/build queues only. Commands are serialized by the dedicated IO thread.
    func setParameter(_ address: UInt64, value: Float) {
        guard value.isFinite else { return }
        let command = OrbitAudioUnitWorkerRequest(.init(address: address, value: value))
        io.commandLock.lock()
        if io.commands.count < 512 { io.commands.append(command) }
        io.commandLock.unlock()
    }
    func setPresetObserver(_ observer: @escaping (Data) -> Void) {
        io.commandLock.lock();io.presetObserver = observer;io.commandLock.unlock()
    }
    func showCustomUI() {
        let command = OrbitAudioUnitWorkerRequest(.init(showUI: true))
        io.commandLock.lock();io.captureCustomState = true; if io.commands.count < 512 { io.commands.append(command) }; io.commandLock.unlock()
    }
    func exportPreset() throws -> Data {
        guard !Thread.isMainThread, !failed else { throw OrbitAudioUnitError.unavailable }
        let command = OrbitAudioUnitWorkerRequest(.init())
        io.commandLock.lock(); io.commands.append(command); io.commandLock.unlock()
        guard command.done.wait(timeout: .now() + 2) == .success,
              let response = command.response else { throw OrbitAudioUnitError.timedOut }
        return response
    }
    func applyFactoryPreset(_ number: Int) throws -> Data {
        guard !Thread.isMainThread,!failed,factoryPresets.contains(where: { $0.number == number }) else { throw OrbitAudioUnitError.invalidPreset }
        let command = OrbitAudioUnitWorkerRequest(.init(presetNumber: number))
        io.commandLock.lock();io.commands.append(command);io.commandLock.unlock()
        guard command.done.wait(timeout: .now()+2) == .success,let data = command.response else { throw OrbitAudioUnitError.timedOut };return data
    }
    /// One hardware-block latency. Never waits for the helper and never emits
    /// late/stale results: only the immediately preceding block is eligible.
    @discardableResult func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                    timestamp: AudioTimeStamp) -> Bool {
        guard frames > 0, frames <= maximumFrames else { return false }
        var count = 0
        for b in buffers {
            guard b.mData != nil, b.mNumberChannels > 0,
                b.mDataByteSize >= frames * Int(b.mNumberChannels) * 4 else { return false }
            count += Int(b.mNumberChannels)
        }
        guard count == channels else { return false }
        serial &+= 1
        var completed: OrbitAudioUnitWorkerSlot?
        for slot in io.slots where OSAtomicAdd32Barrier(0, &slot.state) == 3 {
            if slot.serial == serial - 1 && slot.frames == frames { completed = slot }
            else { OSAtomicCompareAndSwap32Barrier(3, 0, &slot.state) }
        }
        let submission = !bypassed && !failed ? io.slots.first(where: { OSAtomicAdd32Barrier(0, &$0.state) == 0 }) : nil
        let targetMix: Float = completed == nil ? 0 : 1
        let startingMix = wetMix
        var base = 0
        for b in buffers {
            let data = b.mData!.assumingMemoryBound(to: Float.self), n = Int(b.mNumberChannels)
            for f in 0..<frames { for c in 0..<n {
                let index = f * channels + base + c, dry = data[f * n + c]
                submission?.input[index] = dry
                let previous = delayedFrames == frames ? delayed[index] : 0
                let wet = completed?.output[index] ?? previous
                let blend = startingMix + (targetMix-startingMix) * min(1,Float(f+1)/64)
                let mixed = previous + ((wet.isFinite ? wet : previous)-previous)*blend
                data[f * n + c] = bypassed ? dry : mixed
                delayed[index] = dry
            } }
            base += n
        }
        delayedFrames = frames
        wetMix = targetMix
        if let completed { OSAtomicCompareAndSwap32Barrier(3, 0, &completed.state) }
        if let submission {
            submission.frames = frames; submission.serial = serial
            OSAtomicCompareAndSwap32Barrier(0, 1, &submission.state)
        }
        return !failed
    }
    deinit {
        OSAtomicCompareAndSwap32Barrier(0, 1, &io.stopped)
        if io.process.isRunning { io.process.terminate() }
        delayed.deallocate()
    }
}
#endif
