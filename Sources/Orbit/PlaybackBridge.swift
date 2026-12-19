import AppKit
import Carbon

/// Spotify and Music share scripting keys but use different transport suites and duration units. Only fixed event codes and checked
/// numbers cross the process boundary. All replies are decoded on the worker.
enum PlaybackBridge {
  enum Request: Equatable, Sendable {
    case read, artwork, playPause, next, previous, seek(Double), volume(Int), shuffle(Bool), repeatTrack(Bool)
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
    case track(Track), artwork(Data), delivered, idle, closed, denied, unavailable
  }
  typealias Runner = @Sendable (MusicApp, Request) async -> Result

  static func run(_ app: MusicApp, _ request: Request) async -> Result {
    let job = Task.detached(priority: request == .artwork ? .utility : .userInitiated) {
      perform(app, request)
    }
    return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
  }

  typealias Descriptor = NSAppleEventDescriptor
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

  private static func perform(_ app: MusicApp, _ request: Request) -> Result {
    let players = NSRunningApplication.runningApplications(withBundleIdentifier: app.id)
      .filter { !$0.isTerminated && $0.processIdentifier > 0 }
    guard let player = players.first(where: { $0.activationPolicy == .regular }) ?? players.first else {
      return .closed
    }
    return exchange(app, request, target: Descriptor(processIdentifier: player.processIdentifier)) {
      message, timeout in
      guard !player.isTerminated else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(procNotFound)) }
      return try message.sendEvent(options: [.waitForReply, .dontRecord], timeout: timeout)
    }
  }

  // Keep descriptors on the worker thread. A cancelled poll stops after the
  // current event, while commands run independently on a shorter deadline.
  static func exchange(_ app: MusicApp, _ request: Request, target: Descriptor,
    transmit: (Descriptor, TimeInterval) throws -> Descriptor
  ) -> Result {
    var failure: Result?
    let poll = request == .read || request == .artwork
    let deadline = ProcessInfo.processInfo.systemUptime + (poll ? 1.5 : 0.35)
    func event(_ id: UInt32, _ suite: UInt32 = kAECoreSuite) -> Descriptor {
      Descriptor(eventClass: suite, eventID: id, targetDescriptor: target,
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }
    func send(_ message: Descriptor, optional: Bool = false) -> Descriptor? {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard failure == nil, !Task.isCancelled, remaining > 0 else {
        if failure == nil { failure = .unavailable }
        return nil
      }
      do {
        let reply = try transmit(message, min(1, remaining))
        let error = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0
        if error != 0 { throw NSError(domain: NSOSStatusErrorDomain, code: Int(error)) }
        return reply.paramDescriptor(forKeyword: keyDirectObject)
      } catch {
        switch (error as NSError).code {
        case Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent): failure = .denied
        case Int(errAENoSuchObject) where !optional: failure = .idle
        case Int(procNotFound): failure = .closed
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
      _ = send(event(code(command), code(app == .spotify ? "spfy" : "hook")))
      return failure ?? .delivered
    case .seek(let seconds):
      guard seconds.isFinite, (0...86400).contains(seconds) else { return .unavailable }
      return set("pPos", Descriptor(double: seconds))
    case .volume(let level):
      guard app == .spotify, (0...100).contains(level) else { return .unavailable }
      return set("pVol", Descriptor(int32: Int32(level)))
    case .shuffle(let on):
      guard app == .spotify else { return .unavailable }
      return set("pShu", Descriptor(boolean: on))
    case .repeatTrack(let on):
      guard app == .spotify else { return .unavailable }
      return set("pRep", Descriptor(boolean: on))
    case .artwork:
      // raw data of artwork 1 of current track
      guard app == .music, let track = property("pTrk") else { return .unavailable }
      let artwork = Descriptor.record()
      artwork.setDescriptor(Descriptor(typeCode: code("cArt")), forKeyword: AEKeyword(keyAEDesiredClass))
      artwork.setDescriptor(Descriptor(enumCode: OSType(formAbsolutePosition)), forKeyword: AEKeyword(keyAEKeyForm))
      artwork.setDescriptor(Descriptor(int32: 1), forKeyword: AEKeyword(keyAEKeyData))
      artwork.setDescriptor(track, forKeyword: AEKeyword(keyAEContainer))
      guard let spec = artwork.coerce(toDescriptorType: typeObjectSpecifier),
        let bytes = get("pRaw", of: spec)?.data, bytes.count <= 4_194_304
      else { return failure ?? .unavailable }
      return .artwork(bytes)
    case .read:
      guard let state = get("pPlS") else { return failure ?? .unavailable }
      if app == .spotify, state.enumCodeValue == code("kPSS") { return .idle }
      guard let track = property("pTrk"),
        let title = get("pnam", of: track)?.stringValue, !title.isEmpty,
        let duration = get("pDur", of: track)?.doubleValue, duration.isFinite,
        let position = get("pPos")?.doubleValue, position.isFinite else { return failure ?? .idle }
      let artist = get("pArt", of: track, optional: true)?.stringValue ?? ""
      let length = min(max(app == .spotify ? duration / 1000 : duration, 1), 86400)
      var snapshot = Track(title: title, artist: artist, duration: length,
        position: min(max(0, position), length), playing: state.enumCodeValue == code("kPSP"))
      guard app == .spotify else { return failure ?? .track(snapshot) }
      snapshot.artworkURL = get("aUrl", of: track, optional: true)?.stringValue
      snapshot.volume = get("pVol", optional: true).flatMap { item -> Int? in
        guard item.descriptorType == typeSInt32, (0...100).contains(item.int32Value) else { return nil }
        return Int(item.int32Value)
      }
      func flag(_ key: String) -> Bool? {
        guard let value = get(key, optional: true),
          [typeBoolean, typeTrue, typeFalse].contains(value.descriptorType) else { return nil }
        return value.booleanValue
      }
      snapshot.shuffling = flag("pShu")
      snapshot.repeating = flag("pRep")
      return failure ?? .track(snapshot)
    }
  }
}
