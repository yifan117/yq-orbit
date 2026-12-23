import AppKit
import Testing
@testable import Orbit

struct UtilitiesTests {
  @Test func onlyAnOlderRunningCopyOfTheBundledHelperNeedsARestart() {
    let executable = URL(fileURLWithPath: "/Applications/Orbit.app/Contents/Helpers/Orbit Utilities.app/Contents/MacOS/OrbitUtilities")
    let update = Date(timeIntervalSince1970: 1000)
    func restart(_ url: URL?, _ launch: Date?) -> Bool {
      UtilitiesUpdate.needsRestart(running: url, installed: executable, launched: launch, modified: update)
    }
    #expect(restart(executable, update.addingTimeInterval(-1)))
    #expect(!restart(executable, update))
    #expect(!restart(executable, update.addingTimeInterval(1)))
    #expect(!restart(URL(fileURLWithPath: "/tmp/OrbitUtilities"), update.addingTimeInterval(-1)))
    #expect(!restart(nil, update.addingTimeInterval(-1)))
    #expect(!restart(executable, nil))
  }

  @MainActor @Test func laterAndRepeatedLaunchesDoNotRestartUtilities() throws {
    let utilities = OrbitUtilities()
    let app = NSRunningApplication.current
    #expect(!utilities.canRestart(app, route: "discover", approved: nil))
    let first = try #require(utilities.restartRequest)
    #expect(!utilities.canRestart(app, route: "audio", approved: nil))
    let latest = try #require(utilities.restartRequest)
    #expect(latest.route == "audio")
    utilities.respond(to: first, restart: true)
    #expect(utilities.restartRequest === latest)
    utilities.respond(to: latest, restart: false)
    #expect(utilities.restartRequest == nil)
    #expect(utilities.error.isEmpty)
  }

  @MainActor @Test func restartApprovalOnlyCoversTheConfirmedProcessAndRoute() throws {
    let utilities = OrbitUtilities()
    let app = NSRunningApplication.current
    let request = OrbitUtilities.RestartRequest(route: "tools", application: app)
    #expect(utilities.canRestart(app, route: "tools", approved: request))
    #expect(!utilities.canRestart(app, route: "discover", approved: request))
    let other = try #require(NSWorkspace.shared.runningApplications.first { $0 != app })
    #expect(!utilities.canRestart(other, route: "tools", approved: request))
    #expect(utilities.restartRequest?.application == other)
  }

  @Test func islandLinksOpenOnlyKnownOrbitPages() throws {
    for target in IslandDestination.allCases {
      let url = try #require(URL(string: "orbit-mac://island/" + target.rawValue))
      #expect(IslandDestination(url: url) == target)
    }
    for value in ["other://island/tabs", "orbit-mac://other/tools", "orbit-mac://island/",
                  "orbit-mac://island/tabs?reset=true", "orbit-mac://island/appearance#tools",
                  "orbit-mac://island/quit", "orbit-mac://island/tools/extra"] {
      let url = try #require(URL(string: value))
      #expect(IslandDestination(url: url) == nil)
    }
  }
}
