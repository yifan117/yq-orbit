import Foundation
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
