import AppKit
import Combine
import Foundation
// Boundary doubles keep model/render tests away from live hardware and preferences.
struct MixerOutputDevice: Identifiable { var id: String; var uid: String; var name: String }
final class AppVolumeMixer: ObservableObject { static let shared = AppVolumeMixer(); @Published var outputDevices: [MixerOutputDevice] = [] }
final class AudioRingBuffer { init(sampleRate: Double) {}; var sampleRate: Double = 48000; func write(frames: UnsafePointer<Float>,frameCount: Int,channels: Int,gain: Float) {} }
final class AirPlayStreamRegistration { func end() {} }
final class AirPlayRouteManager {
 static let shared = AirPlayRouteManager();static let airPlaySentinelUID = "yqutilities.output.airplay";static var isSpeakerConnected = false
 func prepareToStream()->Bool { false }
 func addAudioStream(appID:String,buffer:AudioRingBuffer)->AirPlayStreamRegistration? { nil }
}
final class TestSuite { var checks = 0;func expect(_ condition: Bool,_ message:String) { precondition(condition,message);checks += 1 } }
@main struct OrbitAudioModelTests {
 @MainActor static func main() {
  let suite = TestSuite();OrbitAudioControlTests.run(suite);OrbitAudioGroupTests.run(suite);print("Audio controls and groups: \(suite.checks) checks passed")
  let keys = TestSuite();OrbitAudioKeyTests.run(keys);print("Software media keys: \(keys.checks) checks passed")
  var checks = 0
  for mode in OrbitMicrophoneMode.allCases { for enabled in [false,true] { for visible in [false,true] { for authorized in [false,true] { for other in [false,true] {
    let expected = enabled && visible && authorized && (mode == .active || (mode == .passive && other))
    precondition(mode.shouldCapture(enabled: enabled,visible: visible,authorized: authorized,otherInputRunning: other) == expected);checks += 1
  } } } } }
  print("Microphone capture policy: \(checks) combinations passed; off, hidden, disabled and denied never capture; passive requires another input client.")
 }
}
