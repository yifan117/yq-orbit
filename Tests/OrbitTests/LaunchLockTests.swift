import Foundation
import Testing

@testable import Orbit

struct LaunchLockTests {
  @Test func onlyOneLaunchAtATimeAndRelaunchAfterExit() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let first = try #require(LaunchLock(file: file))
    withExtendedLifetime(first) {
      #expect(LaunchLock(file: file) == nil)
    }
    // The lock is scoped to the owner and distinct user paths remain independent.
    let other = file.appendingPathExtension("other")
    defer { try? FileManager.default.removeItem(at: other) }
    #expect(LaunchLock(file: other) != nil)
  }

  @Test func anExistingFileDoesNotBlockTheNextStart() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    for _ in 0..<3 {
      let owner = try #require(LaunchLock(file: file))
      withExtendedLifetime(owner) { #expect(LaunchLock(file: file) == nil) }
    }
  }

  @Test func storageFailureDoesNotDisableLaunch() {
    let invalid = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathComponent("missing/lock")
    #expect(LaunchLock(file: invalid) != nil)
  }
}
