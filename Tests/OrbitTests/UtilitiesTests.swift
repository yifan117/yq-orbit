import Foundation
import Testing
@testable import Orbit

struct UtilitiesTests {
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
