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
    func respond(_ request: SpotifyBridge.Request) async -> SpotifyBridge.Result {
      started = true
      let current = revision
      if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
      if denied.contains(.spotify) { return .denied }
      if unavailable { return .unavailable }
      if request != .read { commands.append(.spotify) }
      switch request {
      case .read:
        reads.append(.spotify)
        if idle.contains(.spotify) { return .idle }
        let level = volume.flatMap { (0...100).contains($0) ? Int($0) : nil }
        return .track(.init(title: "Track \(current)", artist: "Spotify", duration: 180,
          position: 45, playing: true, volume: level, shuffling: volume == nil ? nil : false,
          repeating: volume == nil ? nil : true))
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
      Player(isRunning: { self.running.contains($0) }, spotify: { await self.respond($0) }) { app, statement in
        #expect(app == .music)
        if self.denied.contains(app) { return (nil, true) }
        if statement.hasPrefix("return data") { return (nil, false) }
        guard statement.contains("name of current track") else {
          self.commands.append(app)
          self.sent.append(statement)
          return (nil, false)
        }
        self.reads.append(app)
        if self.idle.contains(app) { return (nil, false) }
        let result = NSAppleEventDescriptor.list()
        let values: [NSAppleEventDescriptor] = [
          .init(string: "Track \(self.revision)"), .init(string: app.rawValue),
          .init(double: 200), .init(double: 45), .init(boolean: false),
        ]
        for (index, value) in values.enumerated() { result.insert(value, at: index + 1) }
        return (result, false)
      }
    }
  }

  @Test func spotifyControlsReadBackStateAndNeverTargetMusic() async {
    let f = Players()
    f.volume = 68
    let p = f.make()
    p.connect()
    await p.waitForSpotify()
    #expect(p.playback.shuffling == false && p.playback.repeating == true)
    p.toggleMute()
    await p.waitForSpotify()
    #expect(p.playback.volume == 0)
    p.toggleMute()
    await p.waitForSpotify()
    #expect(p.playback.volume == 68)
    p.toggleShuffle()
    await p.waitForSpotify()
    p.toggleRepeat()
    await p.waitForSpotify()
    p.setVolume(-1)
    p.setVolume(101)
    p.select(.music)
    p.connect()
    await p.waitForSpotify()
    p.toggleMute()
    await p.waitForSpotify()
    p.toggleRepeat()
    await p.waitForSpotify()
    p.toggleShuffle()
    await p.waitForSpotify()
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
    await p.waitForSpotify()
    p.toggleShuffle()
    await p.waitForSpotify()
    p.toggleRepeat()
    await p.waitForSpotify()
    p.toggleMute()
    await p.waitForSpotify()
    p.send(.next)
    await p.waitForSpotify()
    #expect(f.sent == ["next track"] && p.playback.playing)
    f.volume = 101
    p.refresh()
    await p.waitForSpotify()
    #expect(p.playback.volume == nil && p.connected && p.playback.title == "Track 0")
    f.denied.insert(.spotify)
    p.toggleShuffle()
    await p.waitForSpotify()
    #expect(!p.connected && p.playback.message.contains("Automation"))
  }

  @Test func switchingAndReselectingKeepSpotify() async {
    let f = Players()
    let player = f.make()
    player.connect()
    await player.waitForSpotify()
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
    await player.waitForSpotify()
    player.select(.music)
    player.connect()
    await player.waitForSpotify()
    #expect(player.playback.duration == 200)
    player.send(.next)
    await player.waitForSpotify()
    player.select(.spotify)
    player.send(.toggle)
    await player.waitForSpotify()
    player.disconnect()
    player.select(.music)
    #expect(player.connected && player.playback.artist == "Music")
    player.select(.spotify)
    player.send(.previous)
    await player.waitForSpotify()
    #expect(!player.connected && player.playback.title.isEmpty)
    #expect(f.commands == [.music, .spotify])
  }

  @Test func missingTrackAndDeniedAccessAreIndependent() async {
    let f = Players()
    let player = f.make()
    f.idle.insert(.spotify)
    player.connect()
    await player.waitForSpotify()
    #expect(player.connected && player.playback.title.isEmpty)
    player.select(.music)
    f.denied.insert(.music)
    player.connect()
    await player.waitForSpotify()
    #expect(!player.connected && player.playback.message.contains("Automation"))
    player.select(.spotify)
    #expect(player.connected && player.playback.message.contains("Spotify"))
    f.idle.remove(.spotify)
    player.refresh()
    await player.waitForSpotify()
    #expect(player.playback.artist == "Spotify" && player.playback.message.isEmpty)
    f.denied.insert(.spotify)
    player.refresh()
    await player.waitForSpotify()
    player.select(.music)
    player.select(.spotify)
    #expect(!player.connected && player.playback.message.contains("Automation"))
  }

  @Test func returningDoesNotLaunchAClosedPlayer() async {
    let f = Players()
    let player = f.make()
    player.connect()
    await player.waitForSpotify()
    player.select(.music)
    player.connect()
    await player.waitForSpotify()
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
    await player.waitForSpotify()
    player.select(.music)
    player.connect()
    await player.waitForSpotify()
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
    await p.waitForSpotify()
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
    await p.waitForSpotify()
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
    await p.waitForSpotify()
    f.unavailable = true
    p.refresh()
    await p.waitForSpotify()
    #expect(p.playback.title == "Track 0")
    f.unavailable = false
    p.send(.next)
    p.send(.next)
    p.send(.previous)
    p.seek(.nan)
    p.seek(181)
    await p.waitForSpotify()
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
    await first.waitForSpotify()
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
    try await Task.sleep(for: .milliseconds(200))
    await next.waitForSpotify()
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
    await p.waitForSpotify()
    #expect(!prefs.bool(forKey: Player.spotifyKey))
    f.unavailable = false
    f.idle.insert(.spotify)
    p.refresh()
    await p.waitForSpotify()
    #expect(prefs.bool(forKey: Player.spotifyKey))
    f.unavailable = true
    p.refresh()
    await p.waitForSpotify()
    #expect(prefs.bool(forKey: Player.spotifyKey))
    f.denied.insert(.spotify)
    p.refresh()
    await p.waitForSpotify()
    #expect(!p.linked && !prefs.bool(forKey: Player.spotifyKey))
  }
}
