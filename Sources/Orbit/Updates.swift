import AppKit
import Combine
import Sparkle
import SwiftUI

/// The appcast is public. Only the signed release URL gets the download ticket.
@MainActor
final class OrbitUpdates: NSObject, ObservableObject, SPUUpdaterDelegate,
  @preconcurrency SPUStandardUserDriverDelegate
{
  static let shared = OrbitUpdates()
  private var controller: SPUStandardUpdaterController?
  @Published private(set) var enabled = false
  @Published private(set) var ready: String?
  @Published private(set) var onQuit = false
  @Published private(set) var automatic = false
  @Published private(set) var checks = true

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
      updater.publisher(for: \.automaticallyChecksForUpdates).removeDuplicates()
        .assign(to: &$checks)
      updater.publisher(for: \.automaticallyDownloadsUpdates).removeDuplicates()
        .assign(to: &$automatic)
      enabled = true
    #endif
  }

  func checkNow() { controller?.checkForUpdates(nil) }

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
  func standardUserDriverShouldHandleShowingScheduledUpdate(
    _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
  ) -> Bool { false }

  func standardUserDriverWillHandleShowingUpdate(
    _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
  ) {
    if !handleShowingUpdate { ready = update.displayVersionString }
  }

  func updater(
    _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
    immediateInstallationBlock: @escaping () -> Void
  ) -> Bool {
    ready = item.displayVersionString
    onQuit = true
    return false
  }

  func standardUserDriverWillFinishUpdateSession() {
    onQuit = false
    ready = nil
  }
}
