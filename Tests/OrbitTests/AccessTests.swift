import Foundation
import Testing

@testable import Orbit

@MainActor struct AccessTests {
  final class Permission {
    var enabled = false
    var actions = [String]()
  }

  private func fixture(_ run: (Shortcuts, Permission) async -> Void) async {
    let suite = "Orbit.AccessTests." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set([String](), forKey: "apps")
    let permission = Permission()
    let model = Shortcuts(defaults: prefs, trusted: { permission.enabled })
    model.openPrivacy = { url in
      permission.actions.append(url.absoluteString)
      return true
    }
    model.dismiss = { permission.actions.append("dismiss") }
    model.edit = { permission.actions.append("editor") }
    model.accessReady = { permission.actions.append("granted") }
    model.syncEnabled = true
    defer {
      model.accessTask?.cancel()
      model.syncTask?.cancel()
    }
    await run(model, permission)
  }

  @Test func repeatedClicksOnlyOpenPrivacyOnceAndPreservePending() async {
    await fixture { model, permission in
      let item = model.items[0]
      model.place(item, .overflow)
      #expect(!model.syncing)
      for _ in 0..<8 { model.requestAccess() }
      #expect(permission.actions == ["dismiss"])
      // Wait for the handoff, even when the main actor is busy rendering other fixtures.
      let deadline = ContinuousClock.now + .seconds(4)
      while model.openingPrivacy && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
      }
      #expect(
        permission.actions == [
          "dismiss",
          "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        ])
      #expect(model.accessAttempted && !model.openingPrivacy)
      model.checkAgain()
      #expect(!model.accessError.isEmpty)
      permission.enabled = true
      await model.accessTask?.value
      #expect(permission.actions.last == "granted")
      #expect(model.accessGranted && !model.accessAttempted && model.accessError.isEmpty)
      #expect(model.journal.pending == [item.id: "Overflow"])
      #expect(model.placement(item) == .bar)
      #expect(!model.syncing)
    }
  }

  @Test func approvalBeforeOpeningCancelsNavigation() async {
    await fixture { model, permission in
      model.requestAccess()
      permission.enabled = true
      await model.accessTask?.value
      #expect(permission.actions == ["dismiss", "granted"])
      #expect(model.accessGranted)
      #expect(model.journal.pending.isEmpty)
    }
  }

  @Test func staleButtonCannotStartSyncAndRevocationIsReflected() async {
    await fixture { model, permission in
      permission.enabled = true
      model.requestAccess()
      #expect(permission.actions.isEmpty)
      #expect(model.accessGranted)
      #expect(model.journal.pending.isEmpty)
      permission.enabled = false
      model.refreshAccess()
      #expect(!model.accessGranted)
      #expect(!model.syncing)
    }
  }

  @Test func failedLaunchReopensEditorWithHelp() async {
    await fixture { model, permission in
      model.openPrivacy = { _ in false }
      model.requestAccess()
      await model.accessTask?.value
      #expect(permission.actions == ["dismiss", "editor"])
      #expect(!model.accessError.isEmpty)
      #expect(!model.openingPrivacy)
      #expect(!model.accessGranted)
    }
  }

  @Test func revokedAccessCancelsPendingSyncBeforeOpeningMenuSettings() async {
    await fixture { model, permission in
      permission.enabled = true
      model.place(model.items[0], .overflow)
      #expect(model.syncing)
      permission.enabled = false
      model.refreshAccess()
      await model.syncTask?.value
      #expect(!model.syncing)
      #expect(!model.accessGranted)
      #expect(model.journal.pending == ["sound": "Overflow"])
      #expect(model.overflow.isEmpty)
    }
  }
}
