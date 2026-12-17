import Testing
@testable import Orbit

struct UtilitiesTests {
  @MainActor @Test func companionMustBeRunningAndHaveItsIslandEnabled() {
    #expect(!OrbitUtilities.usesAlternativeIsland(running: false, available: true, enabled: true))
    #expect(!OrbitUtilities.usesAlternativeIsland(running: true, available: false, enabled: true))
    #expect(!OrbitUtilities.usesAlternativeIsland(running: true, available: true, enabled: false))
    #expect(OrbitUtilities.usesAlternativeIsland(running: true, available: true, enabled: true))
  }
}
