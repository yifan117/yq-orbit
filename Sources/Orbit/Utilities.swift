import AppKit
import SwiftUI

struct UtilityCapability: Codable, Identifiable {
  let id: String
  let group: String
  let title: String
  let detail: String
  let symbol: String
  var alias: String?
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
    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(Tool.utilities.rawValue).app")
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
  var caretPlacementCompanion: NSRunningApplication? {
    guard let bundle,
      Bundle(url: bundle)?.object(forInfoDictionaryKey: "OrbitCaretPlacementSupport") as? Bool == true
    else { return nil }
    return NSRunningApplication.runningApplications(withBundleIdentifier: Self.identifier)
      .first { $0.bundleURL?.standardizedFileURL == bundle.standardizedFileURL }
  }

  func applyCaretPlacement(_ placement: Placement) async -> Bool {
    guard let companion = caretPlacementCompanion, let bundle,
      await Task.detached(priority: .userInitiated, operation: {
        OrbitCompanionTrust.verify(bundle)
      }).value, !Task.isCancelled else { return false }
    CFPreferencesAppSynchronize("com.yifan117.Orbit" as CFString)
    DistributedNotificationCenter.default().postNotificationName(
      Notification.Name("com.yifan117.Orbit.caretPlacementChanged"), object: nil,
      userInfo: nil, deliverImmediately: true)
    let domain = Self.identifier as CFString
    for _ in 0..<25 {
      guard !Task.isCancelled, !companion.isTerminated else { return false }
      CFPreferencesAppSynchronize(domain)
      let state = CFPreferencesCopyAppValue("orbitCaretPlacementApplied" as CFString, domain)
        as? [String: Any]
      if state?["pid"] as? Int32 == companion.processIdentifier,
        state?["visible"] as? Bool == (placement == .bar) { return true }
      try? await Task.sleep(for: .milliseconds(80))
    }
    return false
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
    utilities.capabilities.filter { query.isEmpty || ([$0.title, $0.detail, $0.alias ?? ""].joined(separator: " ")).localizedCaseInsensitiveContains(query) }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text(Tool.utilities.displayTitle).font(.headline)
        Text("Choose tools for a task or press ⌘K in Utilities to find one.")
          .font(.caption).foregroundStyle(secondaryInk)
        Button("Open My tools") { utilities.open() }.buttonStyle(Chip())
        if !utilities.error.isEmpty { Text(utilities.error).font(.caption).foregroundStyle(peach) }
        TextField("Search tools", text: $query).textFieldStyle(.roundedBorder)
        LazyVStack(alignment: .leading, spacing: 12) {
          ForEach(matches) { item in
            VStack(alignment: .leading, spacing: 3) {
              Label(item.title, systemImage: item.symbol).foregroundStyle(peach)
              Text(item.detail).font(.caption).foregroundStyle(secondaryInk)
            }
          }
          if matches.isEmpty {
            Text(utilities.capabilities.isEmpty ? "The tool list is unavailable. Try reopening Orbit." : "No matching utilities.")
              .font(.caption).foregroundStyle(secondaryInk)
          }
        }
        Text("Captures stay on your Mac. Sharing by link is unavailable.")
          .font(.caption2).foregroundStyle(secondaryInk)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
