import AppKit
import Carbon

/// The desktop player's scripting dictionary. Only fixed event codes and checked
/// numbers cross the process boundary. All replies are decoded on the worker.
enum SpotifyBridge {
  enum Request: Equatable, Sendable {
    case read, playPause, next, previous, seek(Double), volume(Int), shuffle(Bool), repeatTrack(Bool)
  }
  struct Track: Sendable {
    var title: String
    var artist: String
    var duration: Double
    var position: Double
    var playing: Bool
    var artworkURL: String?
    var volume: Int?
    var shuffling: Bool?
    var repeating: Bool?
  }
  enum Result: Sendable {
    case track(Track), delivered, idle, closed, denied, unavailable
  }
  typealias Runner = @Sendable (Request) async -> Result

  static func run(_ request: Request) async -> Result {
    let job = Task.detached(priority: .userInitiated) { perform(request) }
    return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
  }

  private typealias Descriptor = NSAppleEventDescriptor
  private static func code(_ value: String) -> UInt32 {
    value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
  }

  private static func property(_ name: String, of container: Descriptor? = nil) -> Descriptor? {
    let record = Descriptor.record()
    record.setDescriptor(Descriptor(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
    record.setDescriptor(Descriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
    record.setDescriptor(Descriptor(typeCode: code(name)), forKeyword: AEKeyword(keyAEKeyData))
    record.setDescriptor(container ?? .null(), forKeyword: AEKeyword(keyAEContainer))
    return record.coerce(toDescriptorType: typeObjectSpecifier)
  }

  private static func perform(_ request: Request) -> Result {
    let players = NSRunningApplication.runningApplications(withBundleIdentifier: MusicApp.spotify.id)
      .filter { !$0.isTerminated && $0.processIdentifier > 0 }
    guard let player = players.first(where: { $0.activationPolicy == .regular }) ?? players.first else {
      return .closed
    }
    let target = Descriptor(processIdentifier: player.processIdentifier)
    var failure: Result?
    let deadline = ProcessInfo.processInfo.systemUptime + 1.5
    func event(_ id: UInt32, _ suite: UInt32 = kAECoreSuite) -> Descriptor {
      Descriptor(eventClass: suite, eventID: id, targetDescriptor: target,
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }
    func send(_ message: Descriptor, optional: Bool = false) -> Descriptor? {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard failure == nil, !Task.isCancelled, !player.isTerminated, remaining > 0 else {
        if failure == nil { failure = .unavailable }
        return nil
      }
      do {
        let reply = try message.sendEvent(options: [.waitForReply, .dontRecord], timeout: min(1, remaining))
        let error = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0
        if error != 0 { throw NSError(domain: NSOSStatusErrorDomain, code: Int(error)) }
        return reply.paramDescriptor(forKeyword: keyDirectObject)
      } catch {
        switch (error as NSError).code {
        case Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent): failure = .denied
        case Int(errAENoSuchObject) where !optional: failure = .idle
        case Int(errAETimeout): failure = .unavailable
        default: if !optional { failure = .unavailable }
        }
        return nil
      }
    }
    func get(_ key: String, of container: Descriptor? = nil, optional: Bool = false) -> Descriptor? {
      guard let spec = property(key, of: container) else { return nil }
      let message = event(kAEGetData)
      message.setParam(spec, forKeyword: keyDirectObject)
      return send(message, optional: optional)
    }
    func set(_ key: String, _ value: Descriptor) -> Result {
      guard let spec = property(key) else { return .unavailable }
      let message = event(kAESetData)
      message.setParam(spec, forKeyword: keyDirectObject)
      message.setParam(value, forKeyword: keyAEData)
      _ = send(message)
      return failure ?? .delivered
    }
    switch request {
    case .playPause, .next, .previous:
      let command = request == .playPause ? "PlPs" : (request == .next ? "Next" : "Prev")
      _ = send(event(code(command), code("spfy")))
      return failure ?? .delivered
    case .seek(let seconds):
      guard seconds.isFinite, (0...86400).contains(seconds) else { return .unavailable }
      return set("pPos", Descriptor(double: seconds))
    case .volume(let level):
      guard (0...100).contains(level) else { return .unavailable }
      return set("pVol", Descriptor(int32: Int32(level)))
    case .shuffle(let on): return set("pShu", Descriptor(boolean: on))
    case .repeatTrack(let on): return set("pRep", Descriptor(boolean: on))
    case .read:
      guard let state = get("pPlS") else { return failure ?? .unavailable }
      if state.enumCodeValue == code("kPSS") { return .idle }
      guard let track = property("pTrk"),
        let title = get("pnam", of: track)?.stringValue, !title.isEmpty,
        let duration = get("pDur", of: track)?.doubleValue, duration.isFinite,
        let position = get("pPos")?.doubleValue, position.isFinite else { return failure ?? .idle }
      let artist = get("pArt", of: track, optional: true)?.stringValue ?? ""
      let image = get("aUrl", of: track, optional: true)?.stringValue
      let volume = get("pVol", optional: true).flatMap { item -> Int? in
        guard item.descriptorType == typeSInt32, (0...100).contains(item.int32Value) else { return nil }
        return Int(item.int32Value)
      }
      func flag(_ key: String) -> Bool? {
        guard let value = get(key, optional: true),
          [typeBoolean, typeTrue, typeFalse].contains(value.descriptorType) else { return nil }
        return value.booleanValue
      }
      let length = min(max(duration / 1000, 1), 86400)
      let snapshot = Track(title: title, artist: artist, duration: length,
        position: min(max(0, position), length), playing: state.enumCodeValue == code("kPSP"),
        artworkURL: image, volume: volume, shuffling: flag("pShu"), repeating: flag("pRep"))
      return failure ?? .track(snapshot)
    }
  }
}
