import AppKit
import Sparkle
import Testing

@testable import Orbit

@MainActor struct UpdateTests {
  @Test func downloadTicketIsNeverSentToTheFeedOrAnotherHost() {
    let digest = String(repeating: "a", count: 64)
    let ticket = digest + ".1797222000." + digest
    let release = "https://account.getorbitmac.com/v1/update.zip?sha256=" + digest
    let url = URL(string: release)
    #expect(OrbitUpdates.authorization(url: url, ticket: ticket) == "OrbitUpdate " + ticket)
    for bad in [
      "https://getorbitmac.com/updates/orbit.xml",
      release.replacingOccurrences(of: "https:", with: "http:"),
      release.replacingOccurrences(of: ".com/", with: ".com.example.test/"),
      release + "&next=other", release + "#fragment", String(release.dropLast()),
    ] {
      #expect(OrbitUpdates.authorization(url: URL(string: bad), ticket: ticket) == nil)
    }
    for bad in ["", digest, ticket + "\r\n", ticket + "x"] {
      #expect(OrbitUpdates.authorization(url: url, ticket: bad) == nil)
    }
    #expect(OrbitUpdates.authorization(url: url, ticket: nil) == nil)
  }

  @Test func sparkleRecognizesDownloadAndQuietReminderDelegates() {
    let updates = OrbitUpdates()
    for name in [
      "updater:willDownloadUpdate:withRequest:",
      "updater:willInstallUpdateOnQuit:immediateInstallationBlock:",
      "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
      "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
      "standardUserDriverWillFinishUpdateSession",
    ] {
      #expect(updates.responds(to: NSSelectorFromString(name)))
    }
    #expect(updates.supportsGentleScheduledUpdateReminders)
    #expect(!updates.automatic && updates.checks && updates.ready == nil)
    updates.start()
    #expect(!updates.enabled)
  }
}
