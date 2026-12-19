import AppKit
import Carbon
import Testing

@testable import Orbit

// Inspect real Apple Event descriptors against a local responder. Never launch
// a music app, request Automation access or change live playback in tests.
struct PlaybackBridgeTests {
  private typealias Descriptor = NSAppleEventDescriptor

  private func code(_ text: String) -> UInt32 {
    text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
  }

  private func property(_ spec: Descriptor?) -> UInt32? {
    spec?.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue
  }

  @Test(arguments: MusicApp.allCases)
  func transportAndSeekUseTheCorrectSuite(_ app: MusicApp) {
    let commands: [(PlaybackBridge.Request, String)] = [
      (.next, "Next"), (.previous, "Prev"), (.playPause, "PlPs"), (.seek(27.5), "setd"),
    ]
    for (request, id) in commands {
      let result = PlaybackBridge.exchange(app, request, target: .null()) { event, timeout in
        #expect(event.eventID == code(id))
        #expect(timeout > 0 && timeout <= 0.35)
        if case .seek = request {
          #expect(event.eventClass == kAECoreSuite)
          #expect(property(event.paramDescriptor(forKeyword: keyDirectObject)) == code("pPos"))
          #expect(event.paramDescriptor(forKeyword: keyAEData)?.doubleValue == 27.5)
        } else {
          #expect(event.eventClass == code(app == .spotify ? "spfy" : "hook"))
        }
        return event
      }
      guard case .delivered = result else { Issue.record("Transport event failed"); return }
    }
  }

  @Test(arguments: MusicApp.allCases)
  func parseRealReplyTypesAndUnits(_ app: MusicApp) {
    let fields: [String: Descriptor] = [
      "pPlS": .init(enumCode: code("kPSP")), "pnam": .init(string: "Example"),
      "pArt": .init(string: "Artist"), "pPos": .init(double: 32.5),
      "pDur": app == .music ? .init(double: 180.5) : .init(int32: 180500),
      "pShu": .init(boolean: true), "pVol": .init(int32: 32),
      "pRep": .init(boolean: false), "aUrl": .init(string: ""),
    ]
    let result = PlaybackBridge.exchange(app, .read, target: .null()) { event, _ in
      let spec = event.paramDescriptor(forKeyword: keyDirectObject)
      let key = property(spec)
      let name = try #require(fields.keys.first { code($0) == key })
      if ["pArt", "pnam", "pDur", "aUrl"].contains(name) {
        #expect(property(spec?.forKeyword(AEKeyword(keyAEContainer))) == code("pTrk"))
      }
      if app == .music { #expect(!["pShu", "pVol", "pRep", "aUrl"].contains(name)) }
      event.setParam(try #require(fields[name]), forKeyword: keyDirectObject)
      return event
    }
    guard case .track(let track) = result else { Issue.record("Missing track"); return }
    #expect(track.playing && track.title == "Example" && track.artist == "Artist")
    #expect(track.duration == 180.5 && track.position == 32.5)
    #expect(track.volume == (app == .music ? nil : 32))
    #expect(track.shuffling == (app == .music ? nil : true))
    #expect(track.repeating == (app == .music ? nil : false))
  }

  @Test func musicCoverReadsFirstArtworkAndBoundsSize() {
    for count in [5, 4_194_305] {
      let result = PlaybackBridge.exchange(.music, .artwork, target: .null()) { event, _ in
        let raw = event.paramDescriptor(forKeyword: keyDirectObject)
        let art = raw?.forKeyword(AEKeyword(keyAEContainer))
        #expect(property(raw) == code("pRaw"))
        #expect(art?.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue == code("cArt"))
        #expect(art?.forKeyword(AEKeyword(keyAEKeyData))?.int32Value == 1)
        #expect(property(art?.forKeyword(AEKeyword(keyAEContainer))) == code("pTrk"))
        let bytes = Data(repeating: 1, count: count)
        event.setParam(try #require(Descriptor(descriptorType: typeData, data: bytes)), forKeyword: keyDirectObject)
        return event
      }
      switch result {
      case .artwork(let bytes): #expect(bytes.count == 5 && count == 5)
      case .unavailable: #expect(count == 4_194_305)
      default: Issue.record("Unexpected cover result")
      }
    }
  }

  @Test func unsupportedCommandsNeverSendAnEvent() {
    let invalid: [PlaybackBridge.Request] = [.seek(.nan), .seek(-1), .seek(86401),
      .shuffle(true), .volume(45), .repeatTrack(true)]
    for request in invalid {
      _ = PlaybackBridge.exchange(.music, request, target: .null()) { event, _ in
        Issue.record("Sent invalid command")
        return event
      }
    }
  }
}
