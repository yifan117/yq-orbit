import CoreAudio
import Darwin
import Foundation

enum OrbitAudioEffectOrder {
    static let builtIns = ["equalizer","headphones","boost","stereo"]
    static func valid(_ order: [String]?) -> Bool {
        guard let order else { return true }
        return order.count <= 12 && Set(order).count == order.count && order.allSatisfy { id in
            builtIns.contains(id) || (id.hasPrefix("unit:") && UUID(uuidString: String(id.dropFirst(5))).map { "unit:"+$0.uuidString } == id)
        }
    }
    static func resolve(_ saved: [String]?,units: [UUID]) -> [String] {
        let available = builtIns + units.map { "unit:"+$0.uuidString }
        let retained = (saved ?? []).filter { available.contains($0) }
        return retained + available.filter { !retained.contains($0) }
    }
}

struct OrbitAudioBuiltInStage: OptionSet {
    let rawValue: UInt8
    static let equalizer = Self(rawValue: 1), headphones = Self(rawValue: 2)
    static let boost = Self(rawValue: 4), stereo = Self(rawValue: 8)
    static let all: Self = [.equalizer,.headphones,.boost,.stereo]
}

enum OrbitEQFilterKind: Int, Codable, CaseIterable {
    case peak, lowShelf, highShelf, lowPass, highPass
}

struct OrbitEQFilter: Codable, Equatable {
    var kind: OrbitEQFilterKind = .peak
    var frequency: Double
    var gain: Double
    var q: Double = 1.41421356237
    var isValid: Bool {
        frequency.isFinite && (10...40000).contains(frequency)
            && gain.isFinite && (-36...36).contains(gain)
            && q.isFinite && (0.05...30).contains(q)
    }
}

struct OrbitAudioEffectSettings: Codable, Equatable {
    static let frequencies: [Double] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    var bypass = false
    var eqEnabled = false
    var bands = [Double](repeating: 0, count: 10)
    var preamp: Double = 0
    var smartBoost: Double = 0
    var overdrive: Double = 1
    var balance: Double = 0
    var pan = false
    var headphoneName: String?
    var headphonePreamp: Double = 0
    var headphoneFilters: [OrbitEQFilter] = []
    var headphoneEnabled = false
    var metering = false
    var processingOrder: [String]?

    var isValid: Bool {
        bands.count == 10 && bands.allSatisfy { $0.isFinite && (-24...24).contains($0) }
            && preamp.isFinite && (-36...18).contains(preamp)
            && smartBoost.isFinite && (0...1).contains(smartBoost)
            && overdrive.isFinite && (1...4).contains(overdrive)
            && balance.isFinite && (-1...1).contains(balance)
            && headphonePreamp.isFinite && (-36...18).contains(headphonePreamp)
            && headphoneFilters.count <= 32 && headphoneFilters.allSatisfy(\.isValid)
            && (headphoneName?.count ?? 0) <= 200
            && OrbitAudioEffectOrder.valid(processingOrder)
    }
    var requiresProcessing: Bool {
        !bypass && ((eqEnabled && (bands.contains { abs($0) > 0.0001 } || abs(preamp) > 0.0001))
            || smartBoost > 0 || overdrive != 1 || abs(balance) > 0.0001
            || (headphoneEnabled && (!headphoneFilters.isEmpty || headphonePreamp != 0)))
    }
}

/// One control writer, any number of audio readers. Audio readers make one
/// bounded attempt to copy a stable generation; they never wait for the UI.
final class OrbitAudioEffectMailbox: @unchecked Sendable {
    static let header = 10
    static let slots = header + 10 + 32 * 4
    private var generation: Int64 = 0
    private let values = (0..<slots).map { _ in OrbitAudioAtomicFloat(0) }
    var version: Int64 { OSAtomicAdd64Barrier(0, &generation) }

    init(_ settings: OrbitAudioEffectSettings = .init()) { publish(settings) }

    func publish(_ settings: OrbitAudioEffectSettings) {
        guard settings.isValid else { return }
        _ = OSAtomicIncrement64Barrier(&generation)
        values[0].value = settings.bypass ? 1 : 0
        values[1].value = settings.eqEnabled ? 1 : 0
        values[2].value = Float(settings.preamp)
        values[3].value = Float(settings.smartBoost)
        values[4].value = Float(settings.overdrive)
        values[5].value = Float(settings.balance)
        values[6].value = settings.pan ? 1 : 0
        values[7].value = settings.headphoneEnabled ? Float(settings.headphoneFilters.count) : 0
        values[8].value = settings.headphoneEnabled ? Float(settings.headphonePreamp) : 0
        values[9].value = settings.metering ? 1 : 0
        for index in 0..<10 { values[Self.header + index].value = Float(settings.bands[index]) }
        for (index, filter) in settings.headphoneFilters.enumerated() {
            let offset = Self.header + 10 + index * 4
            values[offset].value = Float(filter.kind.rawValue)
            values[offset + 1].value = Float(filter.frequency)
            values[offset + 2].value = Float(filter.gain)
            values[offset + 3].value = Float(filter.q)
        }
        _ = OSAtomicIncrement64Barrier(&generation)
    }

    func copy(into destination: inout [Float], after previous: Int64) -> Int64? {
        let first = version
        guard first != previous, first & 1 == 0, destination.count == Self.slots else { return nil }
        for index in 0..<Self.slots { destination[index] = values[index].value }
        return version == first ? first : nil
    }
}

final class OrbitAudioAtomicFloat: @unchecked Sendable {
    private var bits: Int32
    init(_ value: Float) { bits = Int32(bitPattern: value.bitPattern) }
    var value: Float {
        get { Float(bitPattern: UInt32(bitPattern: OSAtomicAdd32Barrier(0, &bits))) }
        set {
            let replacement = Int32(bitPattern: newValue.bitPattern)
            while true {
                let before = OSAtomicAdd32Barrier(0, &bits)
                if OSAtomicCompareAndSwap32Barrier(before, replacement, &bits) { return }
            }
        }
    }
}

final class OrbitAudioMeter: @unchecked Sendable {
    let peak = OrbitAudioAtomicFloat(0)
    let rms = OrbitAudioAtomicFloat(0)
    let reduction = OrbitAudioAtomicFloat(1)
    let pluginFailed = OrbitAudioAtomicFloat(0)
}

struct OrbitBiquadCoefficients: Equatable {
    var b0: Double = 1, b1: Double = 0, b2: Double = 0, a1: Double = 0, a2: Double = 0
    static func make(_ filter: OrbitEQFilter, sampleRate: Double) -> Self {
        guard filter.isValid, sampleRate.isFinite, sampleRate >= 8000,
              filter.frequency < sampleRate * 0.49,
              filter.kind == .lowPass || filter.kind == .highPass || abs(filter.gain) > 0.00001 else { return .init() }
        let amplitude = pow(10, filter.gain / 40)
        let omega = 2 * Double.pi * filter.frequency / sampleRate
        let cosine = cos(omega), sine = sin(omega)
        let alpha = sine / (2 * filter.q)
        let root = 2 * sqrt(amplitude) * alpha
        let b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double
        switch filter.kind {
        case .peak:
            b0 = 1 + alpha * amplitude; b1 = -2 * cosine; b2 = 1 - alpha * amplitude
            a0 = 1 + alpha / amplitude; a1 = -2 * cosine; a2 = 1 - alpha / amplitude
        case .lowPass:
            b0 = (1-cosine)/2;b1 = 1-cosine;b2 = b0
            a0 = 1+alpha;a1 = -2*cosine;a2 = 1-alpha
        case .highPass:
            b0 = (1+cosine)/2;b1 = -(1+cosine);b2 = b0
            a0 = 1+alpha;a1 = -2*cosine;a2 = 1-alpha
        case .lowShelf:
            b0 = amplitude * ((amplitude + 1) - (amplitude - 1) * cosine + root)
            b1 = 2 * amplitude * ((amplitude - 1) - (amplitude + 1) * cosine)
            b2 = amplitude * ((amplitude + 1) - (amplitude - 1) * cosine - root)
            a0 = (amplitude + 1) + (amplitude - 1) * cosine + root
            a1 = -2 * ((amplitude - 1) + (amplitude + 1) * cosine)
            a2 = (amplitude + 1) + (amplitude - 1) * cosine - root
        case .highShelf:
            b0 = amplitude * ((amplitude + 1) + (amplitude - 1) * cosine + root)
            b1 = -2 * amplitude * ((amplitude - 1) + (amplitude + 1) * cosine)
            b2 = amplitude * ((amplitude + 1) + (amplitude - 1) * cosine - root)
            a0 = (amplitude + 1) - (amplitude - 1) * cosine + root
            a1 = 2 * ((amplitude - 1) - (amplitude + 1) * cosine)
            a2 = (amplitude + 1) - (amplitude - 1) * cosine - root
        }
        guard a0.isFinite, abs(a0) > 1e-12 else { return .init() }
        let result = Self(b0: b0/a0, b1: b1/a0, b2: b2/a0, a1: a1/a0, a2: a2/a0)
        return result.b0.isFinite && result.b1.isFinite && result.b2.isFinite && result.a1.isFinite && result.a2.isFinite ? result : .init()
    }
    func magnitude(at frequency: Double, sampleRate: Double) -> Double {
        let omega = 2 * Double.pi * frequency / sampleRate
        let numeratorReal = b0 + b1 * cos(omega) + b2 * cos(2*omega)
        let numeratorImaginary = -b1 * sin(omega) - b2 * sin(2*omega)
        let denominatorReal = 1 + a1 * cos(omega) + a2 * cos(2*omega)
        let denominatorImaginary = -a1 * sin(omega) - a2 * sin(2*omega)
        let denominator = denominatorReal*denominatorReal + denominatorImaginary*denominatorImaginary
        return denominator > 1e-20 ? sqrt((numeratorReal*numeratorReal + numeratorImaginary*numeratorImaginary)/denominator) : 0
    }
}

private struct OrbitFilterMemory { var z1: Double = 0, z2: Double = 0 }

/// Allocated once per engine. The render path uses only prepared storage,
/// atomics, arithmetic and bounded loops. No Foundation IO, locks or ARC swaps.
final class OrbitAudioEffectProcessor {
    static let maximumFilters = 42
    private let mailbox: OrbitAudioEffectMailbox
    let meter: OrbitAudioMeter
    private let sampleRate: Double
    private let channelCapacity: Int
    private let stages: OrbitAudioBuiltInStage
    private let recordsMeter: Bool
    private var version: Int64 = -1
    private var scratch = [Float](repeating: 0, count: OrbitAudioEffectMailbox.slots)
    private var coefficients = [OrbitBiquadCoefficients](repeating: .init(), count: maximumFilters)
    private var target = [OrbitBiquadCoefficients](repeating: .init(), count: maximumFilters)
    private var memories: [OrbitFilterMemory]
    private var filterCount = 0
    private var bypass = true
    private var boost: Float = 0, overdrive: Float = 1, balance: Float = 0
    private var pan = false
    private var panCos: Float = 1, panSin: Float = 0
    private var targetGain: Float = 1, gain: Float = 1
    private var envelope: Float = 0, smartGain: Float = 1
    private let envelopeAttack: Float, envelopeRelease: Float, gainAttack: Float, gainRelease: Float
    private var channels: [UnsafeMutablePointer<Float>?]
    private var strides: [Int]
    private var framesUntilMeter = 0

    init(mailbox: OrbitAudioEffectMailbox, sampleRate: Double, channelCapacity: Int,
         meter: OrbitAudioMeter = .init(),stages: OrbitAudioBuiltInStage = .all,recordsMeter: Bool = true) {
        self.mailbox = mailbox; self.meter = meter
        self.stages = stages;self.recordsMeter = recordsMeter
        self.sampleRate = sampleRate.isFinite && sampleRate >= 8000 ? sampleRate : 48000
        self.channelCapacity = min(64, max(1, channelCapacity))
        memories = .init(repeating: .init(), count: self.channelCapacity * Self.maximumFilters)
        channels = .init(repeating: nil, count: self.channelCapacity)
        strides = .init(repeating: 0, count: self.channelCapacity)
        envelopeAttack = Float(exp(-1/(self.sampleRate * 0.01)))
        envelopeRelease = Float(exp(-1/(self.sampleRate * 0.3)))
        gainAttack = Float(exp(-1/(self.sampleRate * 0.003)))
        gainRelease = Float(exp(-1/(self.sampleRate * 0.1)))
        readControls(initial: true)
    }

    private func readControls(initial: Bool = false) {
        guard let next = mailbox.copy(into: &scratch, after: version) else { return }
        version = next
        bypass = scratch[0] != 0
        boost = stages.contains(.boost) ? scratch[3] : 0
        overdrive = stages.contains(.boost) ? scratch[4] : 1
        balance = stages.contains(.stereo) ? scratch[5] : 0; pan = scratch[6] != 0
        panCos = cos(abs(balance) * .pi / 2); panSin = sin(abs(balance) * .pi / 2)
        targetGain = Float(pow(10, Double((stages.contains(.equalizer) && scratch[1] != 0 ? scratch[2] : 0) + (stages.contains(.headphones) ? scratch[8] : 0))/20))
        var count = 0
        if stages.contains(.equalizer),scratch[1] != 0 {
            for index in 0..<10 {
                let value = Double(scratch[OrbitAudioEffectMailbox.header + index])
                if abs(value) > 0.00001 {
                    target[count] = .make(.init(frequency: OrbitAudioEffectSettings.frequencies[index], gain: value), sampleRate: sampleRate)
                    count += 1
                }
            }
        }
        let headphoneCount = stages.contains(.headphones) ? min(32, max(0, Int(scratch[7]))) : 0
        for index in 0..<headphoneCount {
            let offset = OrbitAudioEffectMailbox.header + 10 + index * 4
            let kind = OrbitEQFilterKind(rawValue: Int(scratch[offset])) ?? .peak
            target[count] = .make(.init(kind: kind, frequency: Double(scratch[offset+1]), gain: Double(scratch[offset+2]), q: Double(scratch[offset+3])), sampleRate: sampleRate)
            count += 1
        }
        // Neutral removed stages slew out instead of truncating a ringing filter.
        let previous = filterCount
        for index in count..<max(count, previous) { target[index] = .init() }
        filterCount = max(previous, count)
        if initial {
            for index in coefficients.indices { coefficients[index] = target[index] }
            gain = targetGain
        }
    }

    @inline(__always) private func filter(_ value: Float, channel: Int) -> Float {
        var value = Double(value)
        for stage in 0..<filterCount {
            let coefficients = self.coefficients[stage]
            let index = channel * Self.maximumFilters + stage
            let output = coefficients.b0 * value + memories[index].z1
            if !output.isFinite || abs(output) > 128 {
                memories[index] = .init(); value = 0; continue
            }
            let first = coefficients.b1 * value - coefficients.a1 * output + memories[index].z2
            let second = coefficients.b2 * value - coefficients.a2 * output
            memories[index].z1 = abs(first) < 1e-25 ? 0 : first
            memories[index].z2 = abs(second) < 1e-25 ? 0 : second
            value = output
        }
        return Float(value)
    }

    /// Input is interleaved Float32 per AudioBuffer; multiple output buffers
    /// are supported without joining them or reallocating a scratch array.
    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames requested: Int) {
        guard requested > 0 else { return }
        readControls()
        var count = 0, frames = requested
        for buffer in buffers where buffer.mNumberChannels > 0 {
            guard let pointer = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
            let n = Int(buffer.mNumberChannels)
            guard count + n <= channelCapacity else { return }
            frames = min(frames, Int(buffer.mDataByteSize)/(4*n))
            for channel in 0..<n { channels[count] = pointer + channel; strides[count] = n; count += 1 }
        }
        guard frames > 0, count > 0 else { return }
        var peak: Float = 0, squares: Double = 0
        for frame in 0..<frames {
            if !bypass {
                for stage in 0..<filterCount {
                    coefficients[stage].b0 += (target[stage].b0 - coefficients[stage].b0) * 0.002
                    coefficients[stage].b1 += (target[stage].b1 - coefficients[stage].b1) * 0.002
                    coefficients[stage].b2 += (target[stage].b2 - coefficients[stage].b2) * 0.002
                    coefficients[stage].a1 += (target[stage].a1 - coefficients[stage].a1) * 0.002
                    coefficients[stage].a2 += (target[stage].a2 - coefficients[stage].a2) * 0.002
                }
            }
            var linkedSquares: Float = 0
            for channel in 0..<count {
                let index = frame * strides[channel]
                let raw = channels[channel]![index]
                let clean = raw.isFinite ? raw : 0
                let sample = bypass ? clean : filter(clean, channel: channel)
                channels[channel]![index] = sample
                linkedSquares += sample * sample
            }
            let average = linkedSquares / Float(count)
            let coefficient = average > envelope ? envelopeAttack : envelopeRelease
            envelope = average + coefficient * (envelope - average)
            let rms = sqrt(max(0, envelope))
            let desired: Float = rms > 0.0003 ? max(1, min(4, 0.1259 / max(rms, 0.0003))) : 1
            let targetSmartGain = 1 + boost * (desired - 1)
            let smoothing = targetSmartGain < smartGain ? gainAttack : gainRelease
            smartGain = targetSmartGain + smoothing * (smartGain - targetSmartGain)
            gain += (targetGain - gain) * 0.002
            let scalar: Float = bypass ? 1 : gain * overdrive * smartGain
            if !bypass, abs(balance) > 0.00001 {
                for pair in stride(from: 0, to: count - 1, by: 2) {
                    let leftIndex = frame * strides[pair], rightIndex = frame * strides[pair+1]
                    let left = channels[pair]![leftIndex], right = channels[pair+1]![rightIndex]
                    if pan {
                        if balance > 0 {
                            channels[pair]![leftIndex] = left * panCos
                            channels[pair+1]![rightIndex] = right + left * panSin
                        } else {
                            channels[pair]![leftIndex] = left + right * panSin
                            channels[pair+1]![rightIndex] = right * panCos
                        }
                    } else if balance > 0 { channels[pair]![leftIndex] *= 1 - balance }
                    else { channels[pair+1]![rightIndex] *= 1 + balance }
                }
            }
            for channel in 0..<count {
                let index = frame * strides[channel]
                let value = channels[channel]![index] * scalar
                let safe = value.isFinite ? min(64, max(-64, value)) : 0
                channels[channel]![index] = safe
                peak = max(peak, abs(safe)); squares += Double(safe * safe)
            }
        }
        framesUntilMeter -= frames
        if recordsMeter,framesUntilMeter <= 0 {
            meter.peak.value = peak; meter.rms.value = Float(sqrt(squares/Double(frames*count)))
            meter.reduction.value = smartGain
            framesUntilMeter = max(1, Int(sampleRate / 25))
        }
    }
}

enum OrbitHeadphoneProfileError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
}

struct OrbitHeadphoneProfile: Codable, Equatable {
    var name: String
    var preamp: Double
    var filters: [OrbitEQFilter]
    static func parse(_ data: Data, name: String) throws -> Self {
        guard data.count <= 1024*1024, name.count <= 200, let text = String(data: data, encoding: .utf8) else {
            throw OrbitHeadphoneProfileError.invalid("Use a UTF-8 parametric EQ profile smaller than 1 MB.")
        }
        let number = #"(-?(?:\d+(?:\.\d*)?|\.\d+))"#
        let filter = try NSRegularExpression(pattern: #"^Filter\s+\d+:\s+ON\s+(PK|LSC?|HSC?|HP|LP)\s+Fc\s+"# + number + #"\s+Hz(?:\s+Gain\s+"# + number + #"\s+dB)?\s+Q\s+"# + number + #"\s*$"#, options: [.caseInsensitive])
        let preamp = try NSRegularExpression(pattern: #"^Preamp:\s*"# + number + #"\s*dB\s*$"#, options: [.caseInsensitive])
        var result = Self(name: name, preamp: 0, filters: [])
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let ns = line as NSString, range = NSRange(location: 0, length: ns.length)
            if let match = preamp.firstMatch(in: line, range: range) {
                guard let gain = Double(ns.substring(with: match.range(at: 1))), gain.isFinite, (-36...18).contains(gain) else {
                    throw OrbitHeadphoneProfileError.invalid("The profile preamp is outside the supported range.")
                }
                result.preamp = gain
            } else if let match = filter.firstMatch(in: line, range: range) {
                let type = ns.substring(with: match.range(at: 1)).uppercased()
                let gainRange = match.range(at: 3)
                let gain = gainRange.location == NSNotFound ? ((type == "HP" || type == "LP") ? 0.0 : nil) : Double(ns.substring(with: gainRange))
                guard let frequency = Double(ns.substring(with: match.range(at: 2))),
                      let gain,let q = Double(ns.substring(with: match.range(at: 4))) else {
                    throw OrbitHeadphoneProfileError.invalid("The profile contains an invalid numeric value.")
                }
                let kind: OrbitEQFilterKind = type == "LP" ? .lowPass : type == "HP" ? .highPass : type.hasPrefix("L") ? .lowShelf : type.hasPrefix("H") ? .highShelf : .peak
                let value = OrbitEQFilter(kind: kind, frequency: frequency, gain: gain, q: q)
                guard value.isValid, result.filters.count < 32 else {
                    throw OrbitHeadphoneProfileError.invalid("Use up to 32 valid parametric filters.")
                }
                result.filters.append(value)
            } else if line.uppercased().contains(": OFF ") { continue }
            else { throw OrbitHeadphoneProfileError.invalid("This is not a supported AutoEq parametric profile: " + String(line.prefix(80))) }
        }
        guard !result.filters.isEmpty else { throw OrbitHeadphoneProfileError.invalid("The profile contains no active filters.") }
        return result
    }
}
