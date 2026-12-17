import CoreAudio

/// A group's extra network destination, owned by exactly one tap engine.
/// Construct on the existing mixer build queue after the routing manager was
/// activated on main. Retain in the IO callback; call stop after destroying
/// that callback. Only write() executes on the real-time producer thread.
final class OrbitAudioGroupAirPlayFanout {
    private let ring: AudioRingBuffer
    private var registration: AirPlayStreamRegistration?
    let gain: Float
    init?(streamID: String, route: OrbitAudioGroupRoute, sampleRate: Double) {
        guard route.isValid, let gain = route.airPlayGain, gain.isFinite, (0...1).contains(gain),
              sampleRate.isFinite, sampleRate > 0,
              AirPlayRouteManager.isSpeakerConnected,
              AirPlayRouteManager.shared.prepareToStream() else { return nil }
        self.gain = gain
        ring = AudioRingBuffer(sampleRate: sampleRate)
        guard let registration = AirPlayRouteManager.shared.addAudioStream(appID: streamID + ".group-airplay", buffer: ring) else { return nil }
        self.registration = registration
    }
    /// Samples must already carry app/system DSP. The supplied level includes
    /// the source gain and tap compensation; group level is applied once here.
    func write(_ source: AudioBuffer, gain sourceGain: Float = 1) {
        let channels = Int(source.mNumberChannels)
        guard channels > 0, sourceGain.isFinite, sourceGain >= 0,
              let pointer = source.mData?.assumingMemoryBound(to: Float.self) else { return }
        let frames = Int(source.mDataByteSize) / (channels * MemoryLayout<Float>.size)
        guard frames > 0 else { return }
        ring.write(frames: pointer, frameCount: frames, channels: channels, gain: sourceGain * gain)
    }
    /// Control thread, never IO callback.
    func setSampleRate(_ value: Double) { if value.isFinite && value > 0 { ring.sampleRate = value } }
    func stop() { registration?.end(); registration = nil }
    deinit { stop() }
}
