import CoreAudio
import Foundation

@main enum OrbitAudioEffectsTests {
    static func main() throws {
        var checks = 0
        func check(_ ok: Bool,_ message: String) { precondition(ok,message);checks += 1 }
        for rate in [44100.0,48000.0,96000.0] {
            for frequency in OrbitAudioEffectSettings.frequencies where frequency < rate*0.49 {
                for gain in [-12.0,6.0,18.0] {
                    let c = OrbitBiquadCoefficients.make(.init(frequency: frequency,gain: gain),sampleRate: rate)
                    let measured = 20*log10(c.magnitude(at: frequency,sampleRate: rate))
                    check(abs(measured-gain) < 0.001,"Peaking EQ must reach its specified center gain")
                }
            }
        }
        let highPass = OrbitBiquadCoefficients.make(.init(kind: .highPass,frequency: 100,gain: 0,q: 0.707),sampleRate: 48000)
        check(highPass.magnitude(at: 20,sampleRate: 48000) < 0.05 && highPass.magnitude(at: 10000,sampleRate: 48000) > 0.99,"High-pass filters must reject lows and preserve highs")
        let lowPass = OrbitBiquadCoefficients.make(.init(kind: .lowPass,frequency: 1000,gain: 0,q: 0.707),sampleRate: 48000)
        check(lowPass.magnitude(at: 100,sampleRate: 48000) > 0.99 && lowPass.magnitude(at: 10000,sampleRate: 48000) < 0.01,"Low-pass filters must reject highs and preserve lows")
        let passes = try OrbitHeadphoneProfile.parse(Data("Preamp: 0 dB\nFilter 1: ON HP Fc 80 Hz Q 0.707\nFilter 2: ON LP Fc 18000 Hz Q 0.707".utf8),name: "Pass filters")
        check(passes.filters.map(\.kind) == [.highPass,.lowPass],"Custom profiles support high- and low-pass filters without a Gain field")
        let text = "Preamp: -6.3 dB\nFilter 1: ON LSC Fc 105 Hz Gain 6.5 dB Q 0.70\nFilter 2: ON PK Fc 1000 Hz Gain -2.7 dB Q 0.55\nFilter 3: OFF PK Fc 2000 Hz Gain 1 dB Q 1\n"
        let profile = try OrbitHeadphoneProfile.parse(Data(text.utf8),name: "Fixture")
        check(profile.filters.count == 2 && profile.preamp == -6.3,"AutoEq filter and preamp parsing")
        for invalid in ["", "Filter 1: ON PK Fc NaN Hz Gain 3 dB Q 1", "Filter 1: ON PK Fc 1000 Hz Gain 100 dB Q 1", "Filter 1: ON PK Fc 1000 Hz Gain 1 dB Q 0", "<script>hello</script>"] {
            do { _ = try OrbitHeadphoneProfile.parse(Data(invalid.utf8),name: "Bad");preconditionFailure("Invalid import accepted") }
            catch { checks += 1 }
        }
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { samples.deallocate() }
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { list.unsafeMutablePointer.deallocate() }
        list[0] = AudioBuffer(mNumberChannels: 2,mDataByteSize: 4096,mData: samples)
        let unitID = UUID(),unitKey = "unit:"+UUID().uuidString
        check(OrbitAudioEffectOrder.valid(["boost","equalizer",unitKey,"headphones","stereo"]),"Mixed built-in and plug-in ordering is valid")
        check(!OrbitAudioEffectOrder.valid(["boost","boost"]) && !OrbitAudioEffectOrder.valid(["execute"]) && !OrbitAudioEffectOrder.valid(["unit:not-a-uuid"]),"Duplicate, unknown and malformed stages cannot be imported")
        check(OrbitAudioEffectOrder.resolve([unitKey,"stereo"],units: [unitID]) == ["stereo","equalizer","headphones","boost","unit:"+unitID.uuidString],"Removed plug-ins disappear and missing/new stages append once")
        var orderSettings = OrbitAudioEffectSettings();orderSettings.eqEnabled = true;orderSettings.preamp = -12;orderSettings.smartBoost = 1
        let orderBox = OrbitAudioEffectMailbox(orderSettings)
        let eqFirst = OrbitAudioEffectProcessor(mailbox: orderBox,sampleRate: 48000,channelCapacity: 2,stages: .equalizer)
        let boostLast = OrbitAudioEffectProcessor(mailbox: orderBox,sampleRate: 48000,channelCapacity: 2,stages: .boost)
        let boostFirst = OrbitAudioEffectProcessor(mailbox: orderBox,sampleRate: 48000,channelCapacity: 2,stages: .boost)
        let eqLast = OrbitAudioEffectProcessor(mailbox: orderBox,sampleRate: 48000,channelCapacity: 2,stages: .equalizer)
        var firstOutput: Float = 0,lastOutput: Float = 0
        for _ in 0..<400 {
            for n in 0..<1024 { samples[n] = 0.1 };eqFirst.process(list,frames: 512);boostLast.process(list,frames: 512);firstOutput = samples[512]
            for n in 0..<1024 { samples[n] = 0.1 };boostFirst.process(list,frames: 512);eqLast.process(list,frames: 512);lastOutput = samples[512]
        }
        check(firstOutput > lastOutput*2.5 && firstOutput < 0.11,"Reordering actual EQ and nonlinear boost changes audio, with each stage applied exactly once")
        var legacySettings = try JSONSerialization.jsonObject(with: JSONEncoder().encode(orderSettings)) as! [String:Any]
        legacySettings.removeValue(forKey: "processingOrder")
        check(try JSONDecoder().decode(OrbitAudioEffectSettings.self,from: JSONSerialization.data(withJSONObject: legacySettings)).processingOrder == nil,"Old effects settings retain their default order")
        let tail = AudioBufferList.allocate(maximumBuffers: 3)
        defer { tail.unsafeMutablePointer.deallocate() }
        for n in 0..<1024 { samples[n] = 0.1 }
        tail[0] = AudioBuffer(mNumberChannels: 2,mDataByteSize: 16,mData: samples+20)
        tail[1] = AudioBuffer(mNumberChannels: 1,mDataByteSize: 8,mData: samples)
        tail[2] = AudioBuffer(mNumberChannels: 1,mDataByteSize: 8,mData: samples+2)
        samples[0] = 0.1;samples[1] = 0.3;samples[2] = -0.2;samples[3] = -0.4
        let bridge = OrbitSystemAudioScratch(channels: 2,inputLayout: [2,1,1],planar: true)!
        let copied = bridge.copyTap(tail,channels: 2,planar: true)!.mData!.assumingMemoryBound(to: Float.self)
        check(abs(copied[0]-0.1)<0.00001 && abs(copied[1]+0.2)<0.00001 && abs(copied[2]-0.3)<0.00001,"Planar tap tails must interleave without reading microphone input")
        tail.unsafeMutablePointer.pointee.mNumberBuffers = 2
        let missingTap = OrbitSystemAudioScratch(channels: 2,inputLayout: [1,1,1,1],planar: true)!
        check(missingTap.copyTap(tail,channels: 2,planar: true) == nil,"Missing planar tap buffers must never fall back to microphones")
        tail.unsafeMutablePointer.pointee.mNumberBuffers = 1
        let interleavedBridge = OrbitSystemAudioScratch(channels: 2,inputLayout: [2,2],planar: false)!
        check(interleavedBridge.copyTap(tail,channels: 2,planar: false) == nil,"Missing interleaved tap must never select the physical input")
        let mailbox = OrbitAudioEffectMailbox(),meter = OrbitAudioMeter()
        let processor = OrbitAudioEffectProcessor(mailbox: mailbox,sampleRate: 48000,channelCapacity: 2,meter: meter)
        for n in 0..<1024 { samples[n] = Float(n%31)/100 }
        processor.process(list,frames: 512)
        check((0..<1024).allSatisfy { samples[$0] == Float($0%31)/100 },"Neutral processing must preserve exact PCM")
        var settings = OrbitAudioEffectSettings();settings.eqEnabled = true;settings.bands[5] = 6
        let boosted = OrbitAudioEffectProcessor(mailbox: OrbitAudioEffectMailbox(settings),sampleRate: 48000,channelCapacity: 2)
        var inputEnergy: Double = 0,outputEnergy: Double = 0
        for block in 0..<80 {
            for frame in 0..<512 {
                let v = Float(sin(2*Double.pi*1000*Double(block*512+frame)/48000))*0.05
                samples[frame*2] = v;samples[frame*2+1] = v
            }
            if block > 10 { inputEnergy += (0..<1024).reduce(0) { $0+Double(samples[$1]*samples[$1]) } }
            boosted.process(list,frames: 512)
            if block > 10 { outputEnergy += (0..<1024).reduce(0) { $0+Double(samples[$1]*samples[$1]) } }
        }
        check(abs(10*log10(outputEnergy/inputEnergy)-6) < 0.05,"Actual rendered sine must gain 6 dB")
        settings = .init();settings.balance = 1;settings.pan = true
        let pan = OrbitAudioEffectProcessor(mailbox: OrbitAudioEffectMailbox(settings),sampleRate: 48000,channelCapacity: 2)
        for frame in 0..<512 { samples[frame*2] = 0.1;samples[frame*2+1] = 0.2 }
        pan.process(list,frames: 512)
        check(abs(samples[0]) < 0.00001 && abs(samples[1]-0.3) < 0.00001,"Pan must move both channels to selected side")
        settings.bypass = true;mailbox.publish(settings)
        samples[0] = .nan;samples[1] = .infinity
        processor.process(list,frames: 512)
        check(samples[0] == 0 && samples[1] == 0,"Nonfinite samples must be sanitized")
        settings = .init();settings.smartBoost = 1
        let boost = OrbitAudioEffectProcessor(mailbox: OrbitAudioEffectMailbox(settings),sampleRate: 48000,channelCapacity: 2)
        for _ in 0..<500 { for n in 0..<1024 { samples[n] = 0.01 };boost.process(list,frames: 512) }
        check(samples[512] > 0.035 && samples[512] <= 0.04001,"Quiet audio must receive bounded adaptive boost")
        for _ in 0..<200 { for n in 0..<1024 { samples[n] = 0 };boost.process(list,frames: 512) }
        check((0..<1024).allSatisfy { samples[$0] == 0 },"Adaptive boost must not invent audio in silence")
        settings = .init();settings.eqEnabled = true;settings.bands = .init(repeating: 5,count: 10);settings.smartBoost = 0.5
        let perf = OrbitAudioEffectProcessor(mailbox: OrbitAudioEffectMailbox(settings),sampleRate: 48000,channelCapacity: 2)
        let began = Date()
        for _ in 0..<1000 { for n in 0..<1024 { samples[n] = 0.001 };perf.process(list,frames: 512) }
        let elapsed = Date().timeIntervalSince(began)
        check(elapsed < 5,"DSP must remain far below real-time budget")
        print("Audio DSP: \(checks) checks passed; 10-band stereo + adaptive boost, 10.67 seconds rendered in \(String(format: "%.3f",elapsed)) seconds (\(String(format: "%.2f",elapsed/10.6667*100))% of the real-time budget).")
    }
}
