import CoreAudio

/// A fixed aggregate input layout is captured before IO starts. Reject any
/// missing/rearranged buffer rather than guessing which one belongs to a tap:
/// preceding buffers can contain a physical microphone on a duplex device.
final class OrbitSystemAudioScratch {
    static let maximumFrames = 8192
    private let samples: UnsafeMutablePointer<Float>
    private let channels: Int
    private let inputLayout: [UInt32]
    private let planar: Bool
    init?(channels: Int,inputLayout: [UInt32],planar: Bool) {
        guard channels > 0,channels <= 64,!inputLayout.isEmpty,inputLayout.count <= 128 else { return nil }
        if planar {
            guard inputLayout.count >= channels,inputLayout.suffix(channels).allSatisfy({ $0 == 1 }) else { return nil }
        } else { guard inputLayout.last == UInt32(channels) else { return nil } }
        self.channels = channels;self.inputLayout = inputLayout;self.planar = planar
        samples = .allocate(capacity: channels*Self.maximumFrames)
        samples.initialize(repeating: 0,count: channels*Self.maximumFrames)
    }
    func matchesLayout(_ inputs: UnsafeMutableAudioBufferListPointer) -> Bool {
        guard inputs.count == inputLayout.count else { return false }
        for index in inputLayout.indices { if inputs[index].mNumberChannels != inputLayout[index] { return false } }
        let start = planar ? inputs.count-channels : inputs.count-1
        for index in start..<inputs.count {
            if inputs[index].mDataByteSize > UInt32(Self.maximumFrames*Int(inputs[index].mNumberChannels)*4) { return false }
        }
        return true
    }
    func copyTap(_ inputs: UnsafeMutableAudioBufferListPointer,channels: Int,planar: Bool) -> AudioBuffer? {
        guard channels == self.channels,planar == self.planar,matchesLayout(inputs) else { return nil }
        if !planar {
            let source = inputs[inputs.count-1]
            guard source.mData != nil,source.mDataByteSize > 0,
                  source.mDataByteSize % UInt32(channels*4) == 0,
                  source.mDataByteSize <= UInt32(Self.maximumFrames*channels*4) else { return nil }
            return source
        }
        let start = inputs.count-channels
        let frames = Int(inputs[start].mDataByteSize)/4
        guard frames > 0,frames <= Self.maximumFrames else { return nil }
        for index in start..<inputs.count {
            guard inputs[index].mData != nil,inputs[index].mDataByteSize == UInt32(frames*4) else { return nil }
        }
        for channel in 0..<channels {
            let source = inputs[start+channel].mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames { samples[frame*channels+channel] = source[frame] }
        }
        return AudioBuffer(mNumberChannels: UInt32(channels),mDataByteSize: UInt32(frames*channels*4),mData: samples)
    }
    deinit { samples.deallocate() }
}
