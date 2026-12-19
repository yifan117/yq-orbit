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
    var displayTitle: String { message.isEmpty ? title : message }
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
  private var preferences: UserDefaults?
  static let spotifyKey = "orbit.spotify.linked.v1"
  @Published private(set) var spotifyLinked = false
  var linked: Bool { connected || (source == .spotify && spotifyLinked) }
  var connectTitle: String {
    source == .spotify && spotifyLinked ? "Open Spotify" : "Connect \(source.rawValue)"
  }

  // Remember consent only. Never persist song metadata, play state or pending
  // commands, and never launch a player or send a Play event on restoration.
  func restore(_ prefs: UserDefaults) {
    preferences = prefs
    spotifyLinked = prefs.bool(forKey: Self.spotifyKey)
    spotifyAvailabilityChanged()
  }

  func spotifyAvailabilityChanged() {
    guard spotifyLinked, pendingLaunch[.spotify] == nil else { return }
    if isRunning(.spotify) {
      guard sessions[.spotify]?.connected != true else { return }
      sessions[.spotify] = Playback(connected: true, message: "Connecting to Spotify…")
      if source == .spotify { resumeUpdates() }
    } else {
      playerClosed(.spotify)
    }
  }

  private func playerClosed(_ app: MusicApp) {
    if source == app { stopUpdates() }
    sessions[app] = app == .spotify && spotifyLinked
      ? Playback(message: "Controls will return when Spotify opens.") : nil
  }

  func shutdown() {
    stopUpdates()
    pendingLaunch.removeAll()
    sessions.removeAll()
  }

  #if DEBUG
    func waitForScheduledRead() async {
      await delayedRead?.value
      await readTask?.value
    }
    func waitForUpdates() async {
      await readTask?.value
      await commandTask?.value
    }
    func preview(_ track: Playback) { playback = track }
  #endif

  private let isRunning: (MusicApp) -> Bool
  private let run: PlaybackBridge.Runner
  private let now: () -> ContinuousClock.Instant
  init(
    isRunning: @escaping (MusicApp) -> Bool = { $0.running },
    now: @escaping () -> ContinuousClock.Instant = { .now },
    run: @escaping PlaybackBridge.Runner = { await PlaybackBridge.run($0, $1) }
  ) {
    self.isRunning = isRunning
    self.run = run
    self.now = now
  }

  private var artworkTask: Task<Void, Never>?
  private var timer: Timer?
  private(set) var viewers = Set<UUID>()
  private var pendingLaunch = [MusicApp: UUID]()
  private var delayedRead: Task<Void, Never>?
  private var lastRead = Date.distantPast
  private var tick = Date()
  private var readTask: Task<Void, Never>?
  private var commandTask: Task<Void, Never>?
  private var queue: [(request: PlaybackBridge.Request, deadline: ContinuousClock.Instant)] = []
  // Acknowledgement can precede the corresponding metadata update. Keep only
  // the fields changed by successful input, never a second copy of commands.
  private enum Change { case track, playing, position, volume, shuffle, repeating }
  private var awaitingConfirmation = Set<Change>()
  private var failures = 0
  private var observation: NSObjectProtocol?
  private var artworkURL: URL?

  deinit {
    readTask?.cancel()
    commandTask?.cancel()
    artworkTask?.cancel()
    if let observation { DistributedNotificationCenter.default().removeObserver(observation) }
  }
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
      playerClosed(app)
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
    readTask?.cancel()
    readTask = nil
    commandTask?.cancel()
    commandTask = nil
    queue.removeAll()
    awaitingConfirmation.removeAll()
    failures = 0
    if let observation {
      DistributedNotificationCenter.default().removeObserver(observation)
      self.observation = nil
    }
    delayedRead?.cancel()
    delayedRead = nil
    timer?.invalidate()
    timer = nil
    artworkTask?.cancel()
    artworkTask = nil
  }

  func disconnect() {
    if source == .spotify {
      spotifyLinked = false
      preferences?.removeObject(forKey: Self.spotifyKey)
    }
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
    playback = Playback(connected: true, message: "Connecting to \(source.rawValue)…")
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
    if active {
      if source == .spotify && spotifyLinked && !connected { spotifyAvailabilityChanged() }
      else { resumeUpdates() }
    } else { stopUpdates() }
  }

  private func resumeUpdates() {
    delayedRead?.cancel()
    guard connected, !viewers.isEmpty else { return }
    scheduleTimer()
    requestRefresh(after: 70)
  }

  private func requestRefresh(after milliseconds: Int) {
    guard connected, !viewers.isEmpty else { return }
    delayedRead?.cancel()
    delayedRead = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
      guard let self, self.connected, !self.viewers.isEmpty else { return }
      self.refresh()
    }
  }

  private func scheduleTimer() {
    timer?.invalidate()
    timer = nil
    guard !viewers.isEmpty, connected else { return }
    tick = Date()
    if source == .spotify, observation == nil {
      // Use notifications only as a hint. Never trust their payload for a track or command.
      observation = DistributedNotificationCenter.default().addObserver(
        forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in
          guard let self, self.source == .spotify else { return }
          self.requestRefresh(after: 100)
        }
      }
    }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else { timer.invalidate(); return }
        let now = Date()
        let elapsed = max(0, now.timeIntervalSince(self.tick))
        self.tick = now
        if self.playback.playing {
          self.playback.position = min(self.playback.duration, self.playback.position + elapsed)
        }
        if now.timeIntervalSince(self.lastRead) >= (self.source == .spotify ? 2 : 5) {
          self.refresh()
        }
      }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func send(_ command: Command) {
    switch command {
    case .toggle: if enqueue(.playPause) { playback.playing.toggle(); tick = Date() }
    case .next: _ = enqueue(.next)
    case .previous: _ = enqueue(.previous)
    }
  }

  func seek(_ seconds: Double) {
    guard seconds.isFinite, seconds >= 0, seconds <= playback.duration else { return }
    if enqueue(.seek(seconds)) { playback.position = seconds; tick = Date() }
  }

  func setVolume(_ volume: Int) {
    guard source == .spotify, let previous = playback.volume, (0...100).contains(volume),
      enqueue(.volume(volume)) else { return }
    if previous > 0 { unmutedVolume = previous }
    playback.volume = volume
  }

  func toggleMute() { setVolume(playback.volume == 0 ? unmutedVolume : 0) }

  func toggleShuffle() {
    guard source == .spotify, let active = playback.shuffling, enqueue(.shuffle(!active)) else { return }
    playback.shuffling = !active
  }

  func toggleRepeat() {
    guard source == .spotify, let active = playback.repeating, enqueue(.repeatTrack(!active)) else { return }
    playback.repeating = !active
  }

  // Polls make several Apple Event round trips. Stop the poll on the next
  // event boundary, but don't make input wait for its outstanding reply.
  private func enqueue(_ request: PlaybackBridge.Request) -> Bool {
    guard connected, playback.message.isEmpty else { return false }
    switch (queue.last?.request, request) {
    case (.volume?, .volume), (.seek?, .seek), (.shuffle?, .shuffle), (.repeatTrack?, .repeatTrack):
      queue.removeLast()
    default: break
    }
    guard queue.count < 4 else { return false }
    delayedRead?.cancel()
    readTask?.cancel()
    readTask = nil
    queue.append((request, now() + .milliseconds(350)))
    if commandTask == nil {
      commandTask = Task(priority: .userInitiated) { [weak self] in await self?.sendCommands() }
    }
    return true
  }

  private func sendCommands() async {
    // A cancelled worker may first run after a source switch and reconnect.
    guard !Task.isCancelled else { return }
    while !queue.isEmpty {
      let pending = queue.removeFirst()
      guard now() < pending.deadline else {
        playback.message = "Checking \(source.rawValue)…"
        break
      }
      let result = await run(source, pending.request)
      guard !Task.isCancelled else { return }
      guard accept(result) else { return }
      // A timed-out event may still have taken effect. Never retry or fire
      // a backlog after a stall. Reconcile against the actual player instead.
      guard case .delivered = result, queue.isEmpty || now() < pending.deadline else {
        playback.message = "Checking \(source.rawValue)…"
        break
      }
      if !viewers.isEmpty {
        switch pending.request {
        case .previous, .next: awaitingConfirmation.insert(.track)
        case .playPause: awaitingConfirmation.insert(.playing)
        case .seek: awaitingConfirmation.insert(.position)
        case .volume: awaitingConfirmation.insert(.volume)
        case .shuffle: awaitingConfirmation.insert(.shuffle)
        case .repeatTrack: awaitingConfirmation.insert(.repeating)
        case .read, .artwork: break
        }
      }
    }
    if !playback.message.isEmpty { awaitingConfirmation.removeAll() }
    queue.removeAll()
    commandTask = nil
    requestRefresh(after: 100)
  }

  private func accept(_ result: PlaybackBridge.Result) -> Bool {
    switch result {
    case .closed: playerClosed(source); return false
    case .denied:
      disconnect()
      playback.message = "Allow Orbit in Privacy & Security → Automation."
      return false
    case .track, .idle, .delivered:
      if source == .spotify, !spotifyLinked {
        spotifyLinked = true
        preferences?.set(true, forKey: Self.spotifyKey)
      }
    case .artwork, .unavailable: break
    }
    return true
  }

  func refresh() {
    guard connected, readTask == nil, commandTask == nil else { return }
    lastRead = Date()
    readTask = Task { [weak self, run, source] in
      guard !Task.isCancelled else { return }
      let result = await run(source, .read)
      guard !Task.isCancelled, let self else { return }
      self.readTask = nil
      guard self.accept(result) else { return }
      self.apply(result)
    }
  }

  private func apply(_ result: PlaybackBridge.Result) {
    let changes = awaitingConfirmation
    awaitingConfirmation.removeAll()
    // Keep immediate feedback until one bounded follow-up read. The second
    // result is authoritative, even for a repeat or restart of the same track.
    if case .track(let item) = result, changes.contains(where: { field in
      switch field {
      case .track: item.title == playback.title && item.artist == playback.artist
      case .playing: item.playing != playback.playing
      case .position: abs(item.position - playback.position) > 2
      case .volume: item.volume != playback.volume
      case .shuffle: item.shuffling != playback.shuffling
      case .repeating: item.repeating != playback.repeating
      }
    }) {
      requestRefresh(after: 300)
      return
    }
    switch result {
    case .track(let item):
      failures = 0
      tick = Date()
      let url = item.artworkURL.flatMap(Self.coverURL)
      let same = playback.title == item.title && playback.artist == item.artist
        && (source == .music || url == artworkURL)
      let cover = same ? playback.artwork : nil
      playback = Playback(connected: true, title: item.title, artist: item.artist,
        duration: item.duration, position: item.position, playing: item.playing, artwork: cover,
        volume: item.volume, shuffling: item.shuffling, repeating: item.repeating)
      if same && (cover != nil || artworkTask != nil) { return }
      artworkTask?.cancel()
      artworkTask = nil
      if source == .spotify {
        artworkURL = url
        if let url {
          artworkTask = Task { [weak self] in
            let image = await CoverLoader.load(url)
            guard !Task.isCancelled, let self else { return }
            self.playback.artwork = image
          }
        }
      } else {
        artworkTask = Task { [weak self, run] in
          guard !Task.isCancelled, case .artwork(let data) = await run(.music, .artwork), !Task.isCancelled else { return }
          let image = await Task.detached(priority: .utility) { Self.thumbnail(data) }.value
          guard !Task.isCancelled, let self else { return }
          self.playback.artwork = image
        }
      }
    case .idle, .unavailable:
      failures += 1
      if !playback.title.isEmpty, failures == 1 {
        requestRefresh(after: 350)
        return
      }
      artworkTask?.cancel()
      artworkTask = nil
      let message: String
      if case .idle = result { message = "Start a track in \(source.rawValue)." }
      else { message = "Waiting for \(source.rawValue) to respond…" }
      playback = Playback(connected: true, message: message)
    default: break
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
