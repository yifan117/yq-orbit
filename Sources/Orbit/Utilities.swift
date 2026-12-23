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

/// Only navigation is accepted from the companion. Orbit owns the panel and its preferences.
enum IslandDestination: String, CaseIterable {
  case appearance, tabs, tools, clipboard, tiling, capture, bar, shelf, audio

  init?(url: URL) {
    guard let destination = Self.allCases.first(where: {
      url.absoluteString == "orbit-mac://island/" + $0.rawValue
    }) else { return nil }
    self = destination
  }
}

/// Sparkle replaces the app on disk, but an open Utilities process can
/// continue to serve the old About windows until the user quits it.
enum UtilitiesUpdate {
  static func needsRestart(running: URL?, installed: URL, launched: Date?, modified: Date?) -> Bool {
    guard let running, running.standardizedFileURL.path == installed.standardizedFileURL.path,
      let launched, let modified else { return false }
    return launched < modified
  }
}

/// Loads nothing in the companion until the person deliberately opens it.
@MainActor final class OrbitUtilities: ObservableObject {
  static let shared = OrbitUtilities()
  nonisolated static let identifier = "com.yqsoftware.utilities"
  @Published private(set) var error = ""
  private var launchRevision = 0

  final class RestartRequest {
    let route: String
    let application: NSRunningApplication

    init(route: String, application: NSRunningApplication) {
      self.route = route
      self.application = application
    }
  }
  @Published private(set) var restartRequest: RestartRequest?

  // A modal alert blocks every notch control, even when the alert is out of sight.
  func canRestart(_ application: NSRunningApplication, route: String, approved: RestartRequest?) -> Bool {
    if let approved, approved.route == route, approved.application == application { return true }
    restartRequest = RestartRequest(route: route, application: application)
    return false
  }

  func respond(to request: RestartRequest, restart: Bool) {
    guard request === restartRequest else { return }
    restartRequest = nil
    // Recheck the signature and running process after the user has finished their work.
    if restart { launch(route: request.route, approved: request) }
  }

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

  func dismissError() { error = "" }
  func discover() { launch(route: "discover") }
  func open() { launch(route: "tools") }
  func openAudio() { launch(route: "audio") }
  private func confirmCurrentUtilities(in bundle: URL, revision: Int, route: String,
                                       approved: RestartRequest?) async -> Bool {
    let executable = bundle.appendingPathComponent("Contents/MacOS/OrbitUtilities")
    let modified = try? executable.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    guard let old = NSRunningApplication.runningApplications(withBundleIdentifier: Self.identifier)
      .first(where: { UtilitiesUpdate.needsRestart(running: $0.executableURL, installed: executable,
                                                  launched: $0.launchDate, modified: modified) })
    else { return true }

    guard canRestart(old, route: route, approved: approved) else { return false }
    // Use a normal quit request so Utilities can decline or finish pending work.
    if !old.isTerminated { _ = old.terminate() }
    for _ in 0..<50 {
      guard revision == launchRevision else { return false }
      if old.isTerminated { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    error = "Utilities is still running. Finish your work, quit Utilities and open it again."
    return false
  }

  private func launch(route: String, approved: RestartRequest? = nil) {
    restartRequest = nil
    error = ""
    launchRevision += 1
    let revision = launchRevision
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
      guard await self.confirmCurrentUtilities(in: bundle, revision: revision, route: route, approved: approved),
        self.launchRevision == revision else { return }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.arguments = ["--orbit-" + route]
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

struct UtilitiesRestartNotice: View {
  let utilities: OrbitUtilities
  let request: OrbitUtilities.RestartRequest

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Restart Orbit Utilities to finish updating?").font(.headline)
      Text("Save edits and finish recordings first. Orbit will stay open.")
        .font(.caption).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Later") { utilities.respond(to: request, restart: false) }.buttonStyle(Chip())
        Button("Restart Utilities") { utilities.respond(to: request, restart: true) }
          .buttonStyle(Chip(selected: true))
      }
    }
    .padding(10).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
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
        HStack {
          Button("Discover") { utilities.discover() }.buttonStyle(Chip(selected: true))
          Button("Open My tools") { utilities.open() }.buttonStyle(Chip())
        }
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
