import AppKit
import Combine
import Sparkle
import SwiftUI

@MainActor protocol UpdateChecking: AnyObject {
  var automaticallyChecksForUpdates: Bool { get }
  var sessionInProgress: Bool { get }
  var canCheckForUpdates: Bool { get }
  func checkForUpdatesInBackground()
  func checkForUpdates()
}

extension SPUUpdater: UpdateChecking {}

/// The appcast is public. Only the signed release URL gets the download ticket.
@MainActor
final class OrbitUpdates: NSObject, ObservableObject, SPUUpdaterDelegate,
  @preconcurrency SPUStandardUserDriverDelegate
{
  static let shared = OrbitUpdates()
  static let releaseLogURL = URL(string: "https://getorbitmac.com/releases/")!

  // This must run synchronously before Sparkle enters AppKit's modal event loop.
  var prepareForUpdateWindow: (() -> Void)?
  private var controller: SPUStandardUpdaterController?
  @Published private(set) var enabled = false
  @Published private(set) var ready: String?
  @Published private(set) var onQuit = false
  @Published private(set) var automatic = false
  @Published private(set) var checks = true
  @Published private(set) var waitingForCheck = false
  private var started = false

  #if DEBUG
    var reviewProbe: (() -> Void)?
    func previewOffer(_ version: String?) { ready = version }
  #endif

  // Sparkle accepts an extra launch check only immediately after startup.
  // Opening Tools, signing in or revisiting the menu must not start another one.
  func checkAtLaunch(_ updater: UpdateChecking) {
    guard !started else { return }
    started = true
    guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress else { return }
    updater.checkForUpdatesInBackground()
  }

  func start() {
    #if !DEBUG && !ORBIT_PRIVATE_BETA
      guard controller == nil,
        Bundle.main.object(forInfoDictionaryKey: "OrbitBuildChannel") as? String == "customer"
      else { return }
      let standard = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
      controller = standard
      standard.startUpdater()
      let updater = standard.updater
      checkAtLaunch(updater)
      updater.publisher(for: \.automaticallyChecksForUpdates).removeDuplicates()
        .assign(to: &$checks)
      updater.publisher(for: \.automaticallyDownloadsUpdates).removeDuplicates()
        .assign(to: &$automatic)
      enabled = true
    #endif
  }

  func checkNow() {
    #if DEBUG
      if let reviewProbe { prepareForUpdateWindow?(); reviewProbe(); return }
    #endif
    guard let updater = controller?.updater, !waitingForCheck else { return }
    // Let the SwiftUI menu close before requesting keyboard focus. Orbit is an
    // accessory app, so clicking its nonactivating panel need not activate it.
    Task { @MainActor in
      await presentCheck(updater, activate: { NSApp.activate(ignoringOtherApps: true) }) {
        let alert = NSAlert()
        alert.messageText = "Orbit can’t start another update check yet."
        alert.informativeText = "An update may already be running. Try Check for Updates again in a moment."
        alert.addButton(withTitle: "OK")
        alert.runModal()
      }
    }
  }

  func presentCheck(
    _ updater: UpdateChecking, attempts: Int = 50,
    activate: () -> Void, blocked: () -> Void
  ) async {
    guard !waitingForCheck else { return }
    waitingForCheck = true
    defer { waitingForCheck = false }
    // During a background lookup Sparkle temporarily rejects manual checks.
    // A pending offer, on the other hand, can be brought forward immediately.
    for _ in 0..<attempts {
      if updater.canCheckForUpdates { break }
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
    }
    guard !Task.isCancelled else { return }
    prepareForUpdateWindow?()
    activate()
    guard updater.canCheckForUpdates else { blocked(); return }
    updater.checkForUpdates()
  }

  static func label(version: String, build: String) -> String {
    version == build ? "build " + build : version + " (build " + build + ")"
  }

  func setChecks(_ enabled: Bool) {
    guard let updater = controller?.updater else { return }
    if !enabled { updater.automaticallyDownloadsUpdates = false }
    updater.automaticallyChecksForUpdates = enabled
  }

  func setAutomatic(_ enabled: Bool) {
    guard let updater = controller?.updater else { return }
    if enabled { updater.automaticallyChecksForUpdates = true }
    updater.automaticallyDownloadsUpdates = enabled
  }

  static func authorization(url: URL?, ticket: String?) -> String? {
    guard let url, let ticket,
      url.absoluteString.range(
        of: #"^https://account\.getorbitmac\.com/v1/update\.zip\?sha256=[a-f0-9]{64}$"#,
        options: .regularExpression) != nil,
      ticket.range(of: #"^[a-f0-9]{64}\.[0-9]{10}\.[a-f0-9]{64}\z"#, options: .regularExpression)
        != nil
    else { return nil }
    return "OrbitUpdate " + ticket
  }

  func updater(
    _ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem,
    with request: NSMutableURLRequest
  ) {
    let header = Self.authorization(url: request.url, ticket: OrbitAccount.shared.updateTicket)
    request.setValue(header, forHTTPHeaderField: "Authorization")
  }

  var supportsGentleScheduledUpdateReminders: Bool { true }

  func standardUserDriverWillShowModalAlert() {
    // The user may have reopened Orbit while the network request was pending.
    prepareForUpdateWindow?()
  }

  func standardUserDriverShouldHandleShowingScheduledUpdate(
    _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
  ) -> Bool { false }

  func standardUserDriverWillHandleShowingUpdate(
    _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
  ) {
    if handleShowingUpdate {
      prepareForUpdateWindow?()
    } else {
      ready = Self.label(version: update.displayVersionString, build: update.versionString)
    }
  }

  func updater(
    _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
    immediateInstallationBlock: @escaping () -> Void
  ) -> Bool {
    ready = Self.label(version: item.displayVersionString, build: item.versionString)
    onQuit = true
    return false
  }

  func standardUserDriverWillFinishUpdateSession() {
    onQuit = false
    ready = nil
  }
}
