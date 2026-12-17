import Foundation
import Combine
// Explicit device/network registry boundaries. DSP, ordering, render buffers,
// effects storage and Audio Unit hosting below use their production sources.
struct MixerOutputDevice: Identifiable { var id: String;var uid: String;var name: String }
final class AppVolumeMixer: ObservableObject { static let shared = AppVolumeMixer();@Published var outputDevices: [MixerOutputDevice] = [] }
final class AudioRingBuffer { init(sampleRate: Double) {};var sampleRate: Double = 48000;func write(frames: UnsafePointer<Float>,frameCount: Int,channels: Int,gain: Float) {} }
final class AirPlayStreamRegistration { func end() {} }
final class AirPlayRouteManager {
 static let shared = AirPlayRouteManager();static let airPlaySentinelUID = "yqutilities.output.airplay";static var isSpeakerConnected = false
 func prepareToStream()->Bool { false }
 func addAudioStream(appID:String,buffer:AudioRingBuffer)->AirPlayStreamRegistration? { nil }
}
@MainActor final class OrbitSystemAudioController {
 static let shared = OrbitSystemAudioController();var running = false
 func showUnit(_ id: UUID) {}
}
