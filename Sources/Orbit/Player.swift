import AppKit

enum MusicApp: String, CaseIterable {
  case spotify = "Spotify"
  case music = "Music"
  var id: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }
  var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
}

@MainActor final class Player: ObservableObject {
  struct Playback {
    var connected = false
    var title = ""
    var artist = ""
    var duration = 0.0
    var position = 0.0
    var playing = false
    var artwork: NSImage?
    var message = ""
    var volume: Int?
    var shuffling: Bool?
    var repeating: Bool?
  }

  @Published private(set) var source: MusicApp = .spotify
  // Cache at most one track per connected player, in memory only.
  @Published private var sessions = [MusicApp: Playback]()
  private(set) var playback: Playback {
    get { sessions[source] ?? Playback() }
    set { sessions[source] = newValue }
  }
  var connected: Bool { playback.connected }

  #if DEBUG
    func preview(_ track: Playback) { playback = track }
  #endif

  typealias ScriptRunner = (MusicApp, String) -> (value: NSAppleEventDescriptor?, denied: Bool)
  private let isRunning: (MusicApp) -> Bool
  private let runScript: ScriptRunner
  init(
    isRunning: @escaping (MusicApp) -> Bool = { $0.running },
    runScript: @escaping ScriptRunner = Player.appleEvent
  ) {
    self.isRunning = isRunning
    self.runScript = runScript
  }

  private var artworkTask: Task<Void, Never>?
  private var timer: Timer?
  private(set) var viewers = Set<UUID>()
  private var pendingLaunch = [MusicApp: UUID]()
  private var delayedRead: Task<Void, Never>?
  private var lastRead = Date()
  private var unmutedVolume = 50
  enum Command: String {
    case previous = "previous track"
    case toggle = "playpause"
    case next = "next track"
  }

  func select(_ app: MusicApp) {
    guard source != app else { return }
    stopUpdates()
    source = app
    guard connected else { return }
    guard isRunning(app) else {
      disconnect()
      return
    }
    resumeUpdates()
  }

  private func openPlayer() {
    let requested = source
    guard pendingLaunch[requested] == nil else { return }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: requested.id) else {
      playback.message = "\(requested.rawValue) isn’t installed."
      return
    }
    let launch = UUID()
    pendingLaunch[requested] = launch
    NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
      DispatchQueue.main.async {
        guard let self, self.pendingLaunch[requested] == launch else { return }
        self.pendingLaunch[requested] = nil
        guard error == nil, self.isRunning(requested) else {
          self.sessions[requested] = Playback(
            message: "Start \(requested.rawValue), then reconnect.")
          return
        }
        // A late launch never takes focus or sends events to the other player.
        self.sessions[requested] = Playback(connected: true)
        if self.source == requested { self.resumeUpdates() }
      }
    }
  }

  private func stopUpdates() {
    delayedRead?.cancel()
    delayedRead = nil
    timer?.invalidate()
    timer = nil
    artworkTask?.cancel()
    artworkTask = nil
  }

  func disconnect() {
    stopUpdates()
    pendingLaunch[source] = nil
    sessions[source] = nil
  }

  func connect() {
    guard !connected else { return }
    guard isRunning(source) else {
      openPlayer()
      return
    }
    pendingLaunch[source] = nil
    playback = Playback(connected: true)
    refresh()
    scheduleTimer()
  }

  // The notch and detached music or lyrics windows share one timer.
  func visible(_ id: UUID, _ active: Bool) {
    #if DEBUG
      if CommandLine.arguments.contains("--screenshots")
        || CommandLine.arguments.contains("--audit-ui")
      {
        return
      }
    #endif
    let wasVisible = !viewers.isEmpty
    if active { viewers.insert(id) } else { viewers.remove(id) }
    guard wasVisible != !viewers.isEmpty else { return }
    if active { resumeUpdates() } else { stopUpdates() }
  }

  private func resumeUpdates() {
    delayedRead?.cancel()
    guard connected, !viewers.isEmpty else { return }
    scheduleTimer()
    delayedRead = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      guard let self, self.connected, !self.viewers.isEmpty else { return }
      self.refresh()
    }
  }

  private func scheduleTimer() {
    timer?.invalidate()
    timer = nil
    guard !viewers.isEmpty, connected else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        if Date().timeIntervalSince(self.lastRead) >= 5 {
          self.refresh()
        } else if self.playback.playing {
          self.playback.position = min(self.playback.duration, self.playback.position + 1)
        }
      }
    }
  }

  // Only fixed commands and bounded numbers cross the Apple Events boundary.
  private func execute(_ statement: String) -> NSAppleEventDescriptor? {
    guard connected else { return nil }
    guard isRunning(source) else {
      disconnect()
      return nil
    }
    let result = runScript(source, statement)
    if result.denied {
      disconnect()
      playback.message = "Allow Orbit in Privacy & Security → Automation."
      return nil
    }
    return result.value
  }

  nonisolated private static func appleEvent(_ source: MusicApp, _ statement: String)
    -> (value: NSAppleEventDescriptor?, denied: Bool)
  {
    let script = """
      with timeout of 2 seconds
        tell application id "\(source.id)"
          \(statement)
        end tell
      end timeout
      """
    var error: NSDictionary?
    let value = NSAppleScript(source: script)?.executeAndReturnError(&error)
    return (value, error?["NSAppleScriptErrorNumber"] as? Int == -1743)
  }

  func send(_ command: Command) {
    if execute(command.rawValue) != nil { refresh() }
  }

  func seek(_ seconds: Double) {
    guard seconds.isFinite, seconds >= 0, seconds <= playback.duration else { return }
    _ = execute("set player position to \(seconds)")
    refresh()
  }

  func setVolume(_ volume: Int) {
    guard source == .spotify, let previous = playback.volume, (0...100).contains(volume)
    else { return }
    if previous > 0 { unmutedVolume = previous }
    _ = execute("set sound volume to \(volume)")
    refresh()
  }

  func toggleMute() {
    setVolume(playback.volume == 0 ? unmutedVolume : 0)
  }

  func toggleShuffle() {
    guard source == .spotify, let active = playback.shuffling else { return }
    _ = execute("set shuffling to \(active ? "false" : "true")")
    refresh()
  }

  func toggleRepeat() {
    guard source == .spotify, let active = playback.repeating else { return }
    _ = execute("set repeating to \(active ? "false" : "true")")
    refresh()
  }

  func refresh() {
    lastRead = Date()
    let art = source == .spotify ? "artwork url of current track" : "\"\""
    let track =
      "{name of current track, artist of current track, duration of current track, player position, (player state is playing), \(art)}"
    // Preserve track and transport controls when Spotify omits optional properties.
    let query = source == .spotify ? """
      set trackInfo to \(track)
      try
        return trackInfo & {sound volume, shuffling, repeating}
      on error
        return trackInfo
      end try
      """ : "return \(track)"
    guard let data = execute(query), data.numberOfItems == 6 || data.numberOfItems == 9 else {
      if connected {
        artworkTask?.cancel()
        artworkTask = nil
        playback = Playback(connected: true, message: "Start a track in \(source.rawValue).")
      }
      return
    }
    let title = data.atIndex(1)?.stringValue ?? ""
    let artist = data.atIndex(2)?.stringValue ?? ""
    let length = (data.atIndex(3)?.doubleValue ?? 0) / (source == .spotify ? 1000 : 1)
    let duration = length.isFinite ? min(max(length, 1), 86400) : 1
    let offset = data.atIndex(4)?.doubleValue ?? 0
    let sameTrack = playback.title == title && playback.artist == artist
    let cover = sameTrack ? playback.artwork : nil
    var updated = Playback(
      connected: true, title: title, artist: artist, duration: duration,
      position: offset.isFinite ? min(max(offset, 0), duration) : 0,
      playing: data.atIndex(5)?.booleanValue ?? false, artwork: cover)
    if source == .spotify, data.numberOfItems == 9 {
      if let number = data.atIndex(7), number.descriptorType == typeSInt32,
        (0...100).contains(number.int32Value) {
        updated.volume = Int(number.int32Value)
      }
      func flag(_ index: Int) -> Bool? {
        guard let item = data.atIndex(index),
          [typeBoolean, typeTrue, typeFalse].contains(item.descriptorType) else { return nil }
        return item.booleanValue
      }
      updated.shuffling = flag(8)
      updated.repeating = flag(9)
    }
    playback = updated
    if sameTrack && (cover != nil || artworkTask != nil) { return }
    artworkTask?.cancel()
    artworkTask = nil
    let requested = source
    if source == .music {
      if let bytes = execute("return data of artwork 1 of current track")?.data {
        artworkTask = Task {
          let image = await Task.detached(priority: .utility) { Self.thumbnail(bytes) }.value
          if !Task.isCancelled && self.source == requested { self.playback.artwork = image }
        }
      }
    } else if let address = data.atIndex(6)?.stringValue, let url = Self.coverURL(address) {
      artworkTask = Task {
        let image = await CoverLoader.load(url)
        if !Task.isCancelled && self.source == requested { self.playback.artwork = image }
      }
    }
  }

  nonisolated static func coverURL(_ string: String) -> URL? {
    guard let url = URL(string: string), url.scheme == "https", url.host == "i.scdn.co",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil,
      url.fragment == nil, string.hasPrefix("https://i.scdn.co/image/"),
      let key = string.split(separator: "/").last, (16...128).contains(key.count),
      key.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      string == "https://i.scdn.co/image/" + key
    else { return nil }
    return url
  }

  nonisolated static func thumbnail(_ data: Data) -> NSImage? {
    guard data.count <= 4_194_304, let source = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      ["public.png", "public.jpeg"].contains(type),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int,
      (1...4096).contains(width), (1...4096).contains(height),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceThumbnailMaxPixelSize: 256,
          kCGImageSourceCreateThumbnailFromImageAlways: true,
        ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: 128, height: 128))
  }
}

private final class CoverLoader: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  static func load(_ url: URL) async -> NSImage? {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 10
    configuration.httpShouldSetCookies = false
    let session = URLSession(
      configuration: configuration, delegate: CoverLoader(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      let (bytes, response) = try await session.bytes(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200,
        response.mimeType?.hasPrefix("image/") == true
      else { return nil }
      var content = Data()
      for try await byte in bytes {
        guard content.count < 4_194_304 else { return nil }
        content.append(byte)
      }
      return Player.thumbnail(content)
    } catch { return nil }
  }
}
