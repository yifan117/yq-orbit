import AppKit
import SwiftUI

struct UtilityCapability: Codable, Identifiable {
  let id: String
  let group: String
  let title: String
  let detail: String
  let symbol: String
}

/// Loads nothing in the companion until the person deliberately opens it.
@MainActor final class OrbitUtilities: ObservableObject {
  static let shared = OrbitUtilities()
  nonisolated static let identifier = "com.yqsoftware.utilities"
  static let islandChanged = Notification.Name("com.yqsoftware.utilities.islandChanged")
  @Published private(set) var alternativeIsland = false
  @Published private(set) var error = ""
  var onIslandChange: ((Bool) -> Void)?
  private var installed = false
  private var launchRevision = 0
  private var tokens = [NSObjectProtocol]()
  var bundle: URL? {
    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/YQ Utilities.app")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }
  lazy var capabilities: [UtilityCapability] = {
    guard let url = Bundle.main.url(forResource: "UtilitiesCatalog", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let catalog = try? JSONDecoder().decode([UtilityCapability].self, from: data)
    else { return [] }
    return catalog
  }()
  static func usesAlternativeIsland(running: Bool, available: Bool, enabled: Bool) -> Bool {
    running && available && enabled
  }
  func install() {
    guard !installed else { return }
    installed = true
    let workspace = NSWorkspace.shared.notificationCenter
    for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
      tokens.append(workspace.addObserver(forName: event, object: nil, queue: .main) { [weak self] notification in
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
          app.bundleIdentifier == Self.identifier else { return }
        Task { @MainActor in self?.refreshIsland() }
      })
    }
    tokens.append(DistributedNotificationCenter.default().addObserver(
      forName: Self.islandChanged, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in self?.refreshIsland() }
      })
    refreshIsland()
  }
  func refreshIsland() {
    let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Self.identifier }
    // Synchronize only on a launch/quit/explicit companion change; no polling timer.
    CFPreferencesAppSynchronize(Self.identifier as CFString)
    let available = CFPreferencesCopyAppValue("featureAvailable.notch" as CFString, Self.identifier as CFString) as? Bool ?? false
    let enabled = CFPreferencesCopyAppValue("notchEnabled" as CFString, Self.identifier as CFString) as? Bool ?? false
    let active = Self.usesAlternativeIsland(running: running, available: available, enabled: enabled)
    guard active != alternativeIsland else { return }
    alternativeIsland = active
    onIslandChange?(active)
  }
  func open() { launch(route: "tools") }
  func openAudio() { launch(route: "audio") }
  private func launch(route: String) {
    launchRevision += 1;let revision = launchRevision
    guard let bundle else {
      error = "This build does not include the optional audio and utilities workspace."
      return
    }
    Task { [weak self] in
      let trusted = await Task.detached(priority: .userInitiated) { OrbitCompanionTrust.verify(bundle) }.value
      guard let self,self.launchRevision == revision else { return }
      guard trusted else {
        self.error = "The workspace signature does not match Orbit. Reinstall the matching signed build."
        return
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.arguments = [route == "audio" ? "--orbit-audio" : "--orbit-tools"]
      NSWorkspace.shared.open([URL(string: "yqutilities://" + route)!], withApplicationAt: bundle,
        configuration: configuration) { [weak self] _, failure in
          Task { @MainActor in
            guard let self,self.launchRevision == revision else { return }
            self.error = failure?.localizedDescription ?? ""
          }
        }
    }
  }

}

struct UtilitiesView: View {
  @ObservedObject private var utilities = OrbitUtilities.shared
  @State private var query = ""
  private var matches: [UtilityCapability] {
    utilities.capabilities.filter { query.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("YQ Utilities").font(.headline)
        Text("Optional tools from YQ Software Solutions. Choose what runs; permissions are requested separately.")
          .font(.caption).foregroundStyle(secondaryInk)
        Button("Open feature chooser") { utilities.open() }.buttonStyle(Chip())
        if !utilities.error.isEmpty { Text(utilities.error).font(.caption).foregroundStyle(peach) }
        TextField("Find a capability", text: $query).textFieldStyle(.roundedBorder)
        LazyVStack(alignment: .leading, spacing: 12) {
          ForEach(matches) { item in
            VStack(alignment: .leading, spacing: 3) {
              Label(item.title, systemImage: item.symbol).foregroundStyle(peach)
              Text(item.detail).font(.caption).foregroundStyle(secondaryInk)
            }
          }
          if matches.isEmpty {
            Text(utilities.capabilities.isEmpty ? "The catalog is included with the companion build." : "No matching utilities.")
              .font(.caption).foregroundStyle(secondaryInk)
          }
        }
        Text("Integration beta · Hosted sharing is unavailable. Local tools remain on your Mac.")
          .font(.caption2).foregroundStyle(secondaryInk)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
