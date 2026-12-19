import AppKit
import Testing

@testable import Orbit

@MainActor struct PlayerTests {
  @MainActor private final class Players {
    var running = Set(MusicApp.allCases)
    var denied = Set<MusicApp>()
    var idle = Set<MusicApp>()
    var reads = [MusicApp]()
    var commands = [MusicApp]()
    var sent = [String]()
    var volume: Int32?
    var revision = 0

    var delay = 0
    var unavailable = false
    var started = false
    func respond(_ app: MusicApp, _ request: PlaybackBridge.Request) async -> PlaybackBridge.Result {
      if request == .artwork { return .unavailable }
      started = true
      let current = revision
      if app == .spotify, delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
      if denied.contains(app) { return .denied }
      if unavailable { return .unavailable }
      if request != .read { commands.append(app) }
      switch request {
      case .artwork: return .unavailable
      case .read:
        reads.append(app)
        if idle.contains(app) { return .idle }
        let hasModes = app == .spotify && volume != nil
        let level = app == .music ? nil : volume.flatMap { (0...100).contains($0) ? Int($0) : nil }
        return .track(.init(title: "Track \(current)", artist: app.rawValue, duration: app == .spotify ? 180 : 200,
          position: 45, playing: app == .spotify, volume: level, shuffling: hasModes ? false : nil,
          repeating: hasModes ? true : nil))
      case .playPause: sent.append("playpause")
      case .next: sent.append("next track")
      case .previous: sent.append("previous track")
      case .seek(let time): sent.append("seek \(time)")
      case .volume(let value):
        volume = Int32(value)
        sent.append("set sound volume to \(value)")
      case .shuffle(let on): sent.append("set shuffling to \(on)")
      case .repeatTrack(let on): sent.append("set repeating to \(on)")
      }
      return .delivered
    }

    func make() -> Player {
      Player(isRunning: { self.running.contains($0) }, run: { await self.respond($0, $1) })
    }
  }

  @Test func spotifyControlsReadBackStateAndNeverTargetMusic() async {
    let f = Players()
    f.volume = 68
    let p = f.make()
    p.connect()
    await p.waitForUpdates()
    #expect(p.playback.shuffling == false && p.playback.repeating == true)
    p.toggleMute()
    await p.waitForUpdates()
    #expect(p.playback.volume == 0)
    p.toggleMute()
    await p.waitForUpdates()
    #expect(p.playback.volume == 68)
    p.toggleShuffle()
    await p.waitForUpdates()
    p.toggleRepeat()
    await p.waitForUpdates()
    p.setVolume(-1)
    p.setVolume(101)
    p.select(.music)
    p.connect()
    await p.waitForUpdates()
    p.toggleMute()
    await p.waitForUpdates()
    p.toggleRepeat()
    await p.waitForUpdates()
    p.toggleShuffle()
    await p.waitForUpdates()
    #expect(p.playback.volume == nil)
    #expect(
      f.sent == [
        "set sound volume to 0", "set sound volume to 68",
        "set shuffling to true", "set repeating to false",
      ])
    #expect(f.commands.allSatisfy { $0 == .spotify })
  }

  @Test func missingSpotifyControlsDoNotPreventPlayback() async {
    let f = Players()
    let p = f.make()
    p.connect()
    await p.waitForUpdates()
    p.toggleShuffle()
    await p.waitForUpdates()
    p.toggleRepeat()
    await p.waitForUpdates()
    p.toggleMute()
    await p.waitForUpdates()
    p.send(.next)
    await p.waitForUpdates()
    #expect(f.sent == ["next track"] && p.playback.playing)
    f.volume = 101
    p.refresh()
    await p.waitForUpdates()
    #expect(p.playback.volume == nil && p.connected && p.playback.title == "Track 0")
    f.denied.insert(.spotify)
    p.toggleShuffle()
    await p.waitForUpdates()
    #expect(!p.connected && p.playback.message.contains("Automation"))
  }

  @Test func switchingAndReselectingKeepSpotify() async {
    let f = Players()
    let player = f.make()
    player.connect()
    await player.waitForUpdates()
    player.select(.spotify)
    #expect(player.connected && player.playback.playing)
    #expect(player.playback.duration == 180)
    player.select(.music)
    #expect(!player.connected && player.playback.title.isEmpty)
    #expect(player.playback.position == 0 && !player.playback.playing)
    player.select(.spotify)
    #expect(player.connected && player.playback.position == 45)
    #expect(player.playback.artist == "Spotify")
    #expect(f.reads == [.spotify])
  }

  @Test func onlySelectedPlayerReceivesCommandsOrDisconnects() async {
    let f = Players()
    let player = f.make()
    player.connect()
    await player.waitForUpdates()
    player.select(.music)
    player.connect()
    await player.waitForUpdates()
    #expect(player.playback.duration == 200)
    player.send(.next)
    await player.waitForUpdates()
    player.select(.spotify)
    player.send(.toggle)
    await player.waitForUpdates()
    player.disconnect()
    player.select(.music)
    #expect(player.connected && player.playback.artist == "Music")
    player.select(.spotify)
    player.send(.previous)
    await player.waitForUpdates()
    #expect(!player.connected && player.playback.title.isEmpty)
    #expect(f.commands == [.music, .spotify])
  }

  @Test func missingTrackAndDeniedAccessAreIndependent() async {
    let f = Players()
    let player = f.make()
    f.idle.insert(.spotify)
    player.connect()
    await player.waitForUpdates()
    #expect(player.connected && player.playback.title.isEmpty)
    player.select(.music)
    f.denied.insert(.music)
    player.connect()
    await player.waitForUpdates()
    #expect(!player.connected && player.playback.message.contains("Automation"))
    player.select(.spotify)
    #expect(player.connected && player.playback.message.contains("Spotify"))
    f.idle.remove(.spotify)
    player.refresh()
    await player.waitForUpdates()
    #expect(player.playback.artist == "Spotify" && player.playback.message.isEmpty)
    f.denied.insert(.spotify)
    player.refresh()
    await player.waitForUpdates()
    player.select(.music)
    player.select(.spotify)
    #expect(!player.connected && player.playback.message.contains("Automation"))
  }

  @Test func returningDoesNotLaunchAClosedPlayer() async {
    let f = Players()
    let player = f.make()
    player.connect()
    await player.waitForUpdates()
    player.select(.music)
    player.connect()
    await player.waitForUpdates()
    f.running.remove(.spotify)
    player.select(.spotify)
    #expect(!player.connected && player.playback.position == 0)
    player.select(.music)
    #expect(player.connected && player.playback.artist == "Music")
    #expect(f.reads == [.spotify, .music])
  }

  @Test func rapidSwitchesAndPanelReopeningRefreshOnlyVisiblePlayer() async throws {
    let f = Players()
    let player = f.make()
    let viewer = UUID()
    player.visible(viewer, true)
    defer { player.visible(viewer, false) }
    player.connect()
    await player.waitForUpdates()
    player.select(.music)
    player.connect()
    await player.waitForUpdates()
    f.revision = 1
    for _ in 0..<50 {
      player.select(.spotify)
      player.select(.music)
    }
    player.select(.spotify)
    #expect(player.playback.title == "Track 0" && player.connected)
    let deadline = ContinuousClock.now + .seconds(3)
    while f.reads.count < 3 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(f.reads == [.spotify, .music, .spotify])
    #expect(player.playback.title == "Track 1")
    player.visible(viewer, false)
    player.visible(viewer, true)
    player.select(.music)
    player.visible(viewer, false)
    try await Task.sleep(for: .milliseconds(350))
    #expect(f.reads.count == 3)
    #expect(player.connected && player.playback.artist == "Music")
  }

  @Test func slowReadCannotOverwriteNewerInput() async throws {
    let f = Players()
    f.volume = 25
    let p = f.make()
    p.connect()
    await p.waitForUpdates()
    f.delay = 80
    f.started = false
    p.refresh()
    for _ in 0..<1000 where !f.started { await Task.yield() }
    try #require(f.started)
    for _ in 0..<20 { p.refresh() }
    p.send(.toggle)
    p.setVolume(10)
    p.setVolume(20)
    p.setVolume(33)
    p.seek(25)
    p.seek(80)
    #expect(!p.playback.playing && p.playback.position == 80 && p.playback.volume == 33)
    #expect(f.sent.isEmpty)
    await p.waitForUpdates()
    #expect(f.sent == ["playpause", "set sound volume to 33", "seek 80.0"])
    #expect(!p.playback.playing && p.playback.position == 80 && p.playback.volume == 33)
    #expect(f.reads.count == 2)
  }

  @Test func lateReplyAfterDisconnectOrSwitchIsIgnored() async throws {
    let f = Players()
    f.delay = 200
    let p = f.make()
    p.connect()
    for _ in 0..<1000 where !f.started { await Task.yield() }
    try #require(f.started)
    p.select(.music)
    p.connect()
    try await Task.sleep(for: .milliseconds(50))
    #expect(p.source == .music && p.playback.artist == "Music")
    p.select(.spotify)
    p.refresh()
    p.disconnect()
    try await Task.sleep(for: .milliseconds(50))
    #expect(!p.connected && p.playback.title.isEmpty)
  }

  @Test func briefFailureRetainsTrackAndCommandsStayInOrder() async {
    let f = Players()
    let p = f.make()
    p.connect()
    await p.waitForUpdates()
    f.unavailable = true
    p.refresh()
    await p.waitForUpdates()
    #expect(p.playback.title == "Track 0")
    f.unavailable = false
    p.send(.next)
    p.send(.next)
    p.send(.previous)
    p.seek(.nan)
    p.seek(181)
    await p.waitForUpdates()
    #expect(f.sent == ["next track", "next track", "previous track"])
  }

  @Test func spotifySurvivesUpdateWithoutCachingTrackOrStartingPlayback() async throws {
    let name = "OrbitTests.\(UUID())"
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    let f = Players()
    let first = f.make()
    first.restore(prefs)
    #expect(!first.linked)
    first.connect()
    await first.waitForUpdates()
    #expect(first.connected && prefs.bool(forKey: Player.spotifyKey))
    first.shutdown()
    #expect(prefs.persistentDomain(forName: name)?.count == 1)
    let next = f.make()
    next.restore(prefs)
    #expect(next.connected && next.playback.title.isEmpty && !next.playback.playing)
    #expect(f.reads == [.spotify] && f.commands.isEmpty)
    let id = UUID()
    next.visible(id, true)
    defer { next.visible(id, false) }
    await next.waitForScheduledRead()
    #expect(f.reads == [.spotify, .spotify] && f.commands.isEmpty)
    next.select(.music)
    next.disconnect()
    next.select(.spotify)
    #expect(next.connected)
    next.disconnect()
    next.shutdown()
    let last = f.make()
    last.restore(prefs)
    #expect(!last.linked && !prefs.bool(forKey: Player.spotifyKey))
  }

  @Test func spotifyRelaunchOnlyReattachesWhileRemembered() async {
    let name = "OrbitTests.\(UUID())"
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    prefs.set(true, forKey: Player.spotifyKey)
    let f = Players()
    f.running.remove(.spotify)
    let p = f.make()
    p.restore(prefs)
    #expect(!p.connected && p.linked && p.connectTitle == "Open Spotify")
    f.running.insert(.spotify)
    p.spotifyAvailabilityChanged()
    #expect(p.connected && f.commands.isEmpty && f.reads.isEmpty)
    p.select(.music)
    f.running.remove(.spotify)
    p.spotifyAvailabilityChanged()
    #expect(!p.linked && p.source == .music)
    p.select(.spotify)
    #expect(!p.connected && p.linked)
    p.disconnect()
    f.running.insert(.spotify)
    p.spotifyAvailabilityChanged()
    #expect(!p.connected && !p.linked && !prefs.bool(forKey: Player.spotifyKey))
  }

  @Test func spotifyDenialForgetsConsentAndTransientFailureDoesNot() async {
    let name = "OrbitTests.\(UUID())"
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    let f = Players()
    let p = f.make()
    p.restore(prefs)
    f.unavailable = true
    p.connect()
    await p.waitForUpdates()
    #expect(!prefs.bool(forKey: Player.spotifyKey))
    f.unavailable = false
    f.idle.insert(.spotify)
    p.refresh()
    await p.waitForUpdates()
    #expect(prefs.bool(forKey: Player.spotifyKey))
    f.unavailable = true
    p.refresh()
    await p.waitForUpdates()
    #expect(prefs.bool(forKey: Player.spotifyKey))
    f.denied.insert(.spotify)
    p.refresh()
    await p.waitForUpdates()
    #expect(!p.linked && !prefs.bool(forKey: Player.spotifyKey))
  }
}

@MainActor struct PlaybackLatencyTests {
  // Hold a native reply even when cancelled, like an Apple Event that has
  // already left the process. Advance the queue clock without sleeping.
  @MainActor private final class Recorder {
    var now = ContinuousClock.now
    var hold: PlaybackBridge.Request?
    var pending: CheckedContinuation<PlaybackBridge.Result, Never>?
    var attempts = [PlaybackBridge.Request]()
    var targets = [MusicApp]()

    func make(_ app: MusicApp) -> Player {
      let player = Player(isRunning: { _ in true }, now: { self.now },
        run: { await self.respond($0, $1) })
      player.select(app)
      player.preview(.init(connected: true, title: "Track", duration: 200, position: 10))
      return player
    }

    func respond(_ app: MusicApp, _ request: PlaybackBridge.Request) async -> PlaybackBridge.Result {
      if request == .artwork { return .unavailable }
      targets.append(app)
      attempts.append(request)
      if hold == request {
        hold = nil
        return await withCheckedContinuation { pending = $0 }
      }
      if request == .read {
        return .track(.init(title: "New", artist: app.rawValue, duration: 200,
          position: 15, playing: false))
      }
      return .delivered
    }

    func until(_ ready: () -> Bool) async throws {
      for _ in 0..<1_000 where !ready() { await Task.yield() }
      try #require(ready())
    }

    func resume(_ result: PlaybackBridge.Result) {
      pending?.resume(returning: result)
      pending = nil
    }
  }

  @Test(arguments: MusicApp.allCases)
  func inputPassesUnresponsivePollAndItsLateReplyIsIgnored(_ app: MusicApp) async throws {
    let f = Recorder()
    let player = f.make(app)
    f.hold = .read
    defer { f.resume(.unavailable) }
    player.refresh()
    try await f.until { f.pending != nil }
    player.send(.toggle)
    player.seek(70)
    #expect(player.playback.playing && player.playback.position == 70)
    try await f.until { f.attempts == [.read, .playPause, .seek(70)] }
    f.resume(.denied)
    await player.waitForUpdates()
    await Task.yield()
    #expect(player.connected && player.playback.playing && player.playback.position == 70)
    #expect(f.targets.allSatisfy { $0 == app })
  }

  @Test(arguments: MusicApp.allCases)
  func expiredInputsCannotReplayAsABurst(_ app: MusicApp) async throws {
    let f = Recorder()
    let player = f.make(app)
    f.hold = .next
    defer { f.resume(.unavailable) }
    player.send(.next)
    try await f.until { f.pending != nil }
    for _ in 0..<30 { player.send(.next) }
    f.now += .seconds(2)
    f.resume(.delivered)
    await player.waitForUpdates()
    #expect(f.attempts == [.next])
    #expect(player.playback.displayTitle.contains(app.rawValue))
    player.refresh()
    await player.waitForUpdates()
    player.send(.previous)
    await player.waitForUpdates()
    #expect(f.attempts == [.next, .read, .previous])
  }

  @Test(arguments: MusicApp.allCases)
  func timeoutPausesNewCommandsUntilFreshState(_ app: MusicApp) async throws {
    let f = Recorder()
    let player = f.make(app)
    f.hold = .playPause
    defer { f.resume(.unavailable) }
    player.send(.toggle)
    try await f.until { f.pending != nil }
    player.send(.next)
    f.resume(.unavailable)
    await player.waitForUpdates()
    for _ in 0..<10 {
      player.send(.toggle)
      await player.waitForUpdates()
    }
    #expect(f.attempts == [.playPause])
    #expect(player.playback.displayTitle.contains(app.rawValue))
    player.refresh()
    await player.waitForUpdates()
    #expect(player.playback.displayTitle == "New" && !player.playback.playing)
    player.send(.next)
    await player.waitForUpdates()
    #expect(f.attempts == [.playPause, .read, .next])
  }

  @Test func cancelledTaskCannotStealNewPlayerCommands() async {
    let f = Recorder()
    let player = f.make(.spotify)
    player.send(.toggle)
    player.select(.music)
    player.preview(.init(connected: true, title: "Music"))
    player.send(.next)
    await player.waitForUpdates()
    #expect(f.targets == [.music] && f.attempts == [.next])
  }
}
