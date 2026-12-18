import AppKit
import Sparkle
import Testing

@testable import Orbit

@MainActor struct UpdateTests {
  @Test func releaseLogIsPublicAndSeparateFromUpdateChecks() {
    #expect(OrbitUpdates.releaseLogURL.absoluteString == "https://getorbitmac.com/releases/")
  }

  @Test func reviewStripFitsWithoutChangingStoredSize() {
    let state = OrbitState()
    for limit in [CGSize(width: 496, height: 342), CGSize(width: 1500, height: 900)] {
      state.panelLimit = limit
      for (width, height) in [(404, 215), (760, 540)] {
        state.width = CGFloat(width)
        state.height = CGFloat(height)
        for tab in Tab.allCases {
          state.tab = tab
          let before = state.panelSize
          let page = state.bodyHeight
          state.updateAvailable = true
          #expect(state.bodyHeight == page)
          #expect(state.contentHeight == page + 45)
          #expect(state.panelSize.height <= limit.height)
          #expect(state.panelSize.width <= limit.width)
          #expect(state.width == CGFloat(width) && state.height == CGFloat(height))
          if limit.height > 600 { #expect(state.panelSize.height == before.height + 45) }
          state.updateAvailable = false
          #expect(state.panelSize == before)
        }
      }
    }
  }

  @Test func menuKeepsCameraClearAndFitsHeader() {
    for gap: CGFloat in [140, 185, 210, 220] {
      for panel: CGFloat in [404, 480, 540, 760] {
        let wing = NotchGeometry.menuWing(cutout: gap, panelWidth: panel)
        #expect(wing * 2 + gap <= panel)
        #expect(wing >= 87)
      }
    }
    #expect(NotchGeometry.wing >= 39 + 10)
  }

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
      "standardUserDriverWillShowModalAlert",
    ] {
      #expect(updates.responds(to: NSSelectorFromString(name)))
    }
    #expect(updates.supportsGentleScheduledUpdateReminders)
    #expect(!updates.automatic && updates.checks && updates.ready == nil)
    updates.start()
    #expect(!updates.enabled)
  }
}

@MainActor private final class UpdateProbe: UpdateChecking {
  var automaticallyChecksForUpdates = true
  var sessionInProgress = false
  var canCheckForUpdates = true
  var actions = [String]()
  func checkForUpdatesInBackground() { actions.append("background") }
  func checkForUpdates() { actions.append("manual") }
}

extension UpdateTests {
  @Test func manualAndBlockedChecksClearThePanelBeforeActivating() async {
    for available in [true, false] {
      let updates = OrbitUpdates()
      let probe = UpdateProbe()
      probe.canCheckForUpdates = available
      updates.prepareForUpdateWindow = { probe.actions.append("clear") }
      await updates.presentCheck(probe, attempts: 0, activate: { probe.actions.append("activate") }) {
        probe.actions.append("blocked")
      }
      #expect(probe.actions == ["clear", "activate", available ? "manual" : "blocked"])
      updates.standardUserDriverWillShowModalAlert()
      #expect(probe.actions.last == "clear")
    }
  }

  @Test func backgroundChecksDoNotDismissTheNotch() {
    let updates = OrbitUpdates()
    let probe = UpdateProbe()
    updates.prepareForUpdateWindow = { probe.actions.append("clear") }
    updates.checkAtLaunch(probe)
    #expect(probe.actions == ["background"])
  }

  @Test func launchCheckHonoursOptOutAndExistingSession() {
    for enabled in [true, false] {
      for active in [true, false] {
        let probe = UpdateProbe()
        probe.automaticallyChecksForUpdates = enabled
        probe.sessionInProgress = active
        let updates = OrbitUpdates()
        updates.checkAtLaunch(probe)
        probe.sessionInProgress = false
        probe.automaticallyChecksForUpdates = true
        updates.checkAtLaunch(probe)
        #expect(probe.actions == (enabled && !active ? ["background"] : []))
        OrbitUpdates().checkAtLaunch(probe)
        #expect(probe.actions.last == "background")
      }
    }
  }

  @Test func manualReviewFocusesPendingOfferWithAutomaticChecksOff() async {
    let probe = UpdateProbe()
    probe.automaticallyChecksForUpdates = false
    probe.sessionInProgress = true
    let updates = OrbitUpdates()
    await updates.presentCheck(probe, activate: { probe.actions.append("focus") }) {
      probe.actions.append("blocked")
    }
    #expect(probe.actions == ["focus", "manual"])
    #expect(!updates.waitingForCheck)
  }

  @Test func unavailableCheckReportsInsteadOfFailingSilently() async {
    let probe = UpdateProbe()
    probe.canCheckForUpdates = false
    let updates = OrbitUpdates()
    await updates.presentCheck(probe, attempts: 0, activate: { probe.actions.append("focus") }) {
      probe.actions.append("blocked")
    }
    #expect(probe.actions == ["focus", "blocked"])
    #expect(!updates.waitingForCheck)
  }

  @Test func clickDuringLaunchWaitsAndCoalescesRequests() async {
    let probe = UpdateProbe()
    probe.canCheckForUpdates = false
    let updates = OrbitUpdates()
    let retry = Task { @MainActor in
      await updates.presentCheck(probe, activate: { probe.actions.append("focus") }) {
        probe.actions.append("blocked")
      }
    }
    while !updates.waitingForCheck && probe.actions.isEmpty { await Task.yield() }
    #expect(updates.waitingForCheck)
    probe.canCheckForUpdates = true
    await updates.presentCheck(probe, activate: { probe.actions.append("duplicate") }) {}
    await retry.value
    #expect(probe.actions == ["focus", "manual"])
    #expect(!updates.waitingForCheck)
  }

  @Test func patchBuildsHaveDistinctReviewLabels() {
    #expect(OrbitUpdates.label(version: "0.2.6", build: "29") == "0.2.6 (build 29)")
    #expect(OrbitUpdates.label(version: "29", build: "29") == "build 29")
  }
}
