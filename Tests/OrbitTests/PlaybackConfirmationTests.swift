import Foundation
import Testing

@testable import Orbit

@MainActor struct PlaybackConfirmationTests {
  @MainActor private final class SlowUpdate {
    var commands = [PlaybackBridge.Request]()
    var checks = 0

    func reply(_ request: PlaybackBridge.Request) -> PlaybackBridge.Result {
      if request == .artwork { return .unavailable }
      if request != .read {
        commands.append(request)
        return .delivered
      }
      // The player acknowledges the command before updating its properties.
      if !commands.isEmpty { checks += 1 }
      let ready = checks >= 2
      return .track(.init(title: ready && commands.first == .next ? "Second" : "First",
        artist: "Artist", duration: 210, position: 15, playing: ready && commands.first == .playPause))
    }
  }

  @Test(arguments: MusicApp.allCases, [PlaybackBridge.Request.next, .playPause])
  func rechecksStaleMetadataWithoutReplayingInput(_ source: MusicApp, _ command: PlaybackBridge.Request) async throws {
    let lag = SlowUpdate()
    let player = Player(isRunning: { _ in true }, run: { _, request in await lag.reply(request) })
    player.select(source)
    let viewer = UUID()
    player.visible(viewer, true)
    defer { player.visible(viewer, false) }
    player.connect()
    await player.waitForUpdates()
    player.send(command == .next ? .next : .toggle)
    await player.waitForUpdates()
    let end = ContinuousClock.now + .milliseconds(1500)
    while lag.checks < 2 && ContinuousClock.now < end {
      if command == .playPause && !player.playback.playing {
        Issue.record("The stale read reversed a play click")
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    await player.waitForUpdates()
    #expect(lag.commands == [command])
    #expect(lag.checks == 2)
    #expect(player.playback.title == (command == .next ? "Second" : "First"))
    #expect(player.playback.playing == (command == .playPause))
  }
}
