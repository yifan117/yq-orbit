import AppKit
import Testing

@testable import Orbit

@MainActor struct PlayerTests {
  private final class Players {
    var running = Set(MusicApp.allCases)
    var denied = Set<MusicApp>()
    var idle = Set<MusicApp>()
    var reads = [MusicApp]()
    var commands = [MusicApp]()
    var sent = [String]()
    var volume: Int32?
    var revision = 0

    @MainActor func make() -> Player {
      Player(isRunning: { self.running.contains($0) }) { app, statement in
        if self.denied.contains(app) { return (nil, true) }
        if statement.hasPrefix("return data") { return (nil, false) }
        guard statement.contains("name of current track") else {
          self.commands.append(app)
          self.sent.append(statement)
          if statement.hasPrefix("set sound volume to ") {
            self.volume = Int32(statement.split(separator: " ").last!)
          }
          return (nil, false)
        }
        self.reads.append(app)
        if self.idle.contains(app) { return (nil, false) }
        let result = NSAppleEventDescriptor.list()
        let values: [NSAppleEventDescriptor] = [
          .init(string: "Track \(self.revision)"), .init(string: app.rawValue),
          .init(double: app == .spotify ? 180000 : 200), .init(double: 45),
          .init(boolean: app == .spotify), .init(string: ""),
        ]
        for (index, value) in values.enumerated() { result.insert(value, at: index + 1) }
        if let volume = self.volume, app == .spotify, statement.contains("sound volume") {
          result.insert(.init(int32: volume), at: 7)
          result.insert(.init(boolean: false), at: 8)
          result.insert(.init(boolean: true), at: 9)
        }
        return (result, false)
      }
    }
  }

  @Test func spotifyControlsReadBackStateAndNeverTargetMusic() {
    let f = Players()
    f.volume = 68
    let p = f.make()
    p.connect()
    #expect(p.playback.shuffling == false && p.playback.repeating == true)
    p.toggleMute()
    #expect(p.playback.volume == 0)
    p.toggleMute()
    #expect(p.playback.volume == 68)
    p.toggleShuffle()
    p.toggleRepeat()
    p.setVolume(-1)
    p.setVolume(101)
    p.select(.music)
    p.connect()
    p.toggleMute()
    p.toggleRepeat()
    p.toggleShuffle()
    #expect(p.playback.volume == nil)
    #expect(
      f.sent == [
        "set sound volume to 0", "set sound volume to 68",
        "set shuffling to true", "set repeating to false",
      ])
    #expect(f.commands.allSatisfy { $0 == .spotify })
  }

  @Test func missingSpotifyControlsDoNotPreventPlayback() {
    let f = Players()
    let p = f.make()
    p.connect()
    p.toggleShuffle()
    p.toggleRepeat()
    p.toggleMute()
    p.send(.next)
    #expect(f.sent == ["next track"] && p.playback.playing)
    f.volume = 101
    p.refresh()
    #expect(p.playback.volume == nil && p.connected && p.playback.title == "Track 0")
    f.denied.insert(.spotify)
    p.toggleShuffle()
    #expect(!p.connected && p.playback.message.contains("Automation"))
  }

  @Test func switchingAndReselectingKeepSpotify() {
    let f = Players()
    let player = f.make()
    player.connect()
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

  @Test func onlySelectedPlayerReceivesCommandsOrDisconnects() {
    let f = Players()
    let player = f.make()
    player.connect()
    player.select(.music)
    player.connect()
    #expect(player.playback.duration == 200)
    player.send(.next)
    player.select(.spotify)
    player.send(.toggle)
    player.disconnect()
    player.select(.music)
    #expect(player.connected && player.playback.artist == "Music")
    player.select(.spotify)
    player.send(.previous)
    #expect(!player.connected && player.playback.title.isEmpty)
    #expect(f.commands == [.music, .spotify])
  }

  @Test func missingTrackAndDeniedAccessAreIndependent() {
    let f = Players()
    let player = f.make()
    f.idle.insert(.spotify)
    player.connect()
    #expect(player.connected && player.playback.title.isEmpty)
    player.select(.music)
    f.denied.insert(.music)
    player.connect()
    #expect(!player.connected && player.playback.message.contains("Automation"))
    player.select(.spotify)
    #expect(player.connected && player.playback.message.contains("Spotify"))
    f.idle.remove(.spotify)
    player.refresh()
    #expect(player.playback.artist == "Spotify" && player.playback.message.isEmpty)
    f.denied.insert(.spotify)
    player.refresh()
    player.select(.music)
    player.select(.spotify)
    #expect(!player.connected && player.playback.message.contains("Automation"))
  }

  @Test func returningDoesNotLaunchAClosedPlayer() {
    let f = Players()
    let player = f.make()
    player.connect()
    player.select(.music)
    player.connect()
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
    player.select(.music)
    player.connect()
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
}
