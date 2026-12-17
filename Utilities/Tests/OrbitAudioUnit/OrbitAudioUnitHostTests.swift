import AudioToolbox
import Foundation

@main struct OrbitAudioUnitHostTests {
    static func main() async throws {
        let catalog = OrbitAudioUnitCatalog.discover()
        precondition(!catalog.isEmpty && Set(catalog.map(\.id)).count == catalog.count)
        let lowpass = catalog.first { $0.manufacturer == kAudioUnitManufacturer_Apple && $0.subtype == kAudioUnitSubType_LowPassFilter }!
        let unit = try await OrbitAudioUnitInstance.load(lowpass, sampleRate: 48000, channels: 2, maximumFrames: 1024)
        unit.unit.parameterTree?.parameter(withAddress: AUParameterAddress(kLowPassParam_CutoffFrequency))?.value = 500
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: 2048)
        defer { samples.deallocate() }
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { list.unsafeMutablePointer.deallocate() }
        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8192, mData: samples)
        var inputEnergy: Double = 0, outputEnergy: Double = 0
        for block in 0..<10 {
            for frame in 0..<1024 {
                let sample = Float(sin(2 * .pi * 12000 * Double(block * 1024 + frame) / 48000)) * 0.1
                samples[frame * 2] = sample; samples[frame * 2 + 1] = sample
            }
            if block > 1 { inputEnergy += (0..<2048).reduce(0) { $0 + Double(samples[$1] * samples[$1]) } }
            let ok = unit.process(list, frames: 1024, timestamp: AudioTimeStamp())
            if !ok { print("Render status:", unit.lastRenderStatus); fflush(stdout) }
            precondition(ok)
            if block > 1 { outputEnergy += (0..<2048).reduce(0) { $0 + Double(samples[$1] * samples[$1]) } }
        }
        precondition(outputEnergy / inputEnergy < 0.01, "Lowpass must actually attenuate the 12 kHz input")
        unit.bypassed = true
        for n in 0..<2048 { samples[n] = Float(n % 2) * 0.1 }
        precondition(unit.process(list, frames: 1024, timestamp: AudioTimeStamp()))
        precondition((0..<2048).allSatisfy { samples[$0] == Float($0 % 2) * 0.1 }, "Bypass must preserve exact samples")
        unit.bypassed = false
        precondition(!unit.process(list, frames: 1025, timestamp: AudioTimeStamp()))
        let data = try OrbitAudioUnitPresets.encode(unit: unit.unit, descriptor: lowpass)
        _ = try OrbitAudioUnitPresets.decode(data, for: lowpass)
        let other = catalog.first { $0.id != lowpass.id }!
        do { _ = try OrbitAudioUnitPresets.decode(data, for: other); fatalError("Wrong component preset accepted") }
        catch OrbitAudioUnitError.invalidPreset { }
        do { _ = try OrbitAudioUnitPresets.decode(Data(repeating: 0, count: OrbitAudioUnitPresets.maximumBytes + 1), for: lowpass); fatalError("Oversized preset accepted") }
        catch OrbitAudioUnitError.oversizedPreset { }
        let chain = try await Task.detached {
            try OrbitAudioUnitChain(settings: [OrbitAudioUnitSetting(descriptor: lowpass)], sampleRate: 48000, channels: 2, maximumFrames: 1024)
        }.value
        for n in 0..<2048 { samples[n] = 0 }
        precondition(chain.process(list, frames: 1024, timestamp: AudioTimeStamp()))
        var ordered = OrbitAudioEffectSettings();ordered.smartBoost = 1
        var effect = OrbitAudioUnitSetting(descriptor: lowpass);effect.parameters = [String(kLowPassParam_CutoffFrequency):500]
        let sharedBox = OrbitAudioEffectMailbox(ordered),unitKey = "unit:"+effect.id.uuidString
        let chains = try await Task.detached {
            let early = try OrbitAudioPreparedPipeline(context: .init(mailbox: sharedBox,meter: .init(),
                signature: .init(units: [effect],order: [unitKey,"boost"]),streamID: "test-early"),sampleRate: 48000,channels: 2)
            let late = try OrbitAudioPreparedPipeline(context: .init(mailbox: sharedBox,meter: .init(),
                signature: .init(units: [effect],order: ["boost",unitKey]),streamID: "test-late"),sampleRate: 48000,channels: 2)
            return (early,late)
        }.value
        var earlyEnergy: Double = 0,lateEnergy: Double = 0
        for block in 0..<300 {
            for n in 0..<2048 { samples[n] = Float(sin(2 * .pi * 1000 * Double(block*1024+n/2)/48000))*0.1 }
            chains.0.process(list,frames: 1024,timestamp: AudioTimeStamp())
            if block > 200 { earlyEnergy += (0..<2048).reduce(0) { $0+Double(samples[$1]*samples[$1]) } }
            for n in 0..<2048 { samples[n] = Float(sin(2 * .pi * 1000 * Double(block*1024+n/2)/48000))*0.1 }
            chains.1.process(list,frames: 1024,timestamp: AudioTimeStamp())
            if block > 200 { lateEnergy += (0..<2048).reduce(0) { $0+Double(samples[$1]*samples[$1]) } }
        }
        precondition(earlyEnergy > lateEnergy*3,"Production pipeline must place real Audio Units before or after nonlinear built-in effects")
        print("Unified production pipeline passed: real lowpass Audio Unit moved across adaptive boost changes measured output.")
        let domain = "com.orbit.audio-tests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        await MainActor.run {
            let rack = OrbitAudioUnitRack(preferences: preferences)
            let setting = OrbitAudioUnitSetting(descriptor: lowpass)
            rack.replace(["fixture":[setting]])
            let revision = rack.settings(sourceID: "fixture")[0].preparationID
            rack.receiveCapturedState(setting.id,data: data)
            precondition(rack.settings(sourceID: "fixture")[0].preset == data,"Custom-interface state must be saved")
            precondition(rack.settings(sourceID: "fixture")[0].preparationID == revision,"Capturing live state must not rebuild and detach its custom interface")
            let reopened = OrbitAudioUnitRack(preferences: preferences)
            precondition(reopened.settings(sourceID: "fixture")[0].preset == data,"Custom-interface state must survive relaunch")
            rack.receiveCapturedState(setting.id,data: Data([1,2,3]))
            precondition(rack.settings(sourceID: "fixture")[0].preset == data,"Malformed captured state must not replace a valid preset")
        }
        if CommandLine.arguments.count > 1 {
            let helper = URL(fileURLWithPath: CommandLine.arguments[1])
            let remote = try await Task.detached {
                try OrbitAudioUnitRemoteInstance(descriptor: lowpass, sampleRate: 48000, channels: 2,
                    maximumFrames: 1024, preset: nil,
                    parameters: [String(kLowPassParam_CutoffFrequency): 500], helperURL: helper)
            }.value
            precondition(!remote.parameters.isEmpty)
            var remoteEnergy: Double = 0
            for block in 0..<12 {
                for frame in 0..<1024 {
                    let value = Float(sin(2 * .pi * 12000 * Double(block * 1024 + frame) / 48000)) * 0.1
                    samples[frame * 2] = value; samples[frame * 2 + 1] = value
                }
                precondition(remote.process(list, frames: 1024, timestamp: AudioTimeStamp()))
                if block > 2 { remoteEnergy += (0..<2048).reduce(0) { $0 + Double(samples[$1] * samples[$1]) } }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            precondition(remoteEnergy < 0.1, "The separate helper must attenuate real audio")
            remote.setParameter(UInt64(kLowPassParam_CutoffFrequency), value: 18000)
            try await Task.sleep(nanoseconds: 50_000_000)
            let remotePreset = try await Task.detached { try remote.exportPreset() }.value
            _ = try OrbitAudioUnitPresets.decode(remotePreset, for: lowpass)
            remote.bypassed = true
            for n in 0..<2048 { samples[n] = 0.125 }
            precondition(remote.process(list, frames: 1024, timestamp: AudioTimeStamp()))
            precondition((0..<2048).allSatisfy { samples[$0] == 0.125 })
            remote.bypassed = false
            _ = remote.process(list,frames: 1024,timestamp: AudioTimeStamp())
            kill(remote.workerPID,SIGKILL)
            try await Task.sleep(nanoseconds: 100_000_000)
            _ = remote.process(list,frames: 1024,timestamp: AudioTimeStamp())
            try await Task.sleep(nanoseconds: 100_000_000)
            let began = Date()
            precondition(!remote.process(list,frames: 1024,timestamp: AudioTimeStamp()))
            precondition(Date().timeIntervalSince(began) < 0.02,"A crashed plug-in must never block audio rendering")
            precondition((0..<2048).allSatisfy { samples[$0].isFinite },"A crashed plug-in must fail open to finite audio")
            print("Isolated helper passed: PCM processing, remote parameters, preset export, exact bypass, worker-crash dry fallback and nonblocking callback.")
        }
        print("Audio Unit tests passed: discovery, real lowpass response, stereo rendering, exact bypass, frame bounds, preset round-trip/identity/size guards, custom-state persistence without interface detachment, prepared render chain. Registered effects: \(catalog.count).")
    }
}
