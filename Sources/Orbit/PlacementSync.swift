import AppKit
import ApplicationServices

// A request is not a placement. Only commit after the native switch has
// been verified, so failed or interrupted moves keep the last working copy.
struct VisibilityJournal {
  private let defaults: UserDefaults
  private(set) var placements: [String: String]
  private(set) var pending: [String: String]
  private(set) var proxies: Set<String>
  private(set) var native: Set<String>

  init(_ defaults: UserDefaults) {
    self.defaults = defaults
    placements = defaults.dictionary(forKey: "placements") as? [String: String] ?? [:]
    pending = defaults.dictionary(forKey: "requestedPlacements") as? [String: String] ?? [:]
    proxies = Set(defaults.stringArray(forKey: "proxyPins") ?? [])
    native = Set(defaults.stringArray(forKey: "nativeItems") ?? [])
    // Old versions recorded original visibility. Only the identity of the
    // native control matters now. Its old value can never override Bar.
    let legacy = defaults.dictionary(forKey: "originalVisibility") ?? [:]
    native.formUnion(legacy.keys)
    proxies.subtract(native)
    for id in defaults.stringArray(forKey: "pendingVisibility") ?? [] {
      pending[id] = placements[id] == Placement.overflow.rawValue ? "Overflow" : "Bar"
      if let visible = legacy[id] as? Bool {
        placements[id] = visible ? "Bar" : "Overflow"
      } else {
        placements[id] = "Bar"
      }
    }
    for (id, value) in placements where value == "Off" {
      placements[id] = Placement.bar.rawValue
      pending[id] = Placement.bar.rawValue
    }
    save()
    defaults.removeObject(forKey: "originalVisibility")
    defaults.removeObject(forKey: "pendingVisibility")
  }

  func placement(_ id: String) -> Placement {
    placements[id].flatMap(Placement.init(rawValue:)) ?? .bar
  }

  func requested(_ id: String) -> Placement {
    pending[id].flatMap(Placement.init(rawValue:)) ?? placement(id)
  }

  mutating func markNative(_ ids: Set<String>) -> Bool {
    guard !ids.isSubset(of: native) || !ids.isDisjoint(with: proxies) else { return false }
    native.formUnion(ids)
    proxies.subtract(ids)
    save()
    return true
  }

  mutating func request(_ ids: [String], _ target: Placement) {
    for id in ids { pending[id] = target.rawValue }
    defaults.set(pending, forKey: "requestedPlacements")
  }

  mutating func finish(_ id: String, _ target: Placement, proxy: Bool) {
    guard pending[id] == target.rawValue else { return }
    if proxy {
      guard !native.contains(id) else { return }
      if target == .bar { proxies.insert(id) } else { proxies.remove(id) }
    } else {
      native.insert(id)
      proxies.remove(id)
    }
    placements[id] = target.rawValue
    pending.removeValue(forKey: id)
    save()
  }

  private func save() {
    defaults.set(placements, forKey: "placements")
    defaults.set(Array(native), forKey: "nativeItems")
    defaults.set(Array(proxies), forKey: "proxyPins")
    defaults.set(pending, forKey: "requestedPlacements")
  }
}

extension Shortcuts {
  var pendingNames: String {
    items.compactMap { item in
      journal.pending[item.id].map { item.name + " → " + $0 }
    }.joined(separator: ", ")
  }

  func shouldPin(_ item: Shortcut) -> Bool {
    placement(item) == .bar && journal.proxies.contains(item.id)
  }

  static let privacyPane = URL(
    string:
      "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

  static var accessPaneName: String {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
      ? "Device Control and Data Access" : "Accessibility"
  }

  @discardableResult
  func refreshAccess() -> Bool {
    let current = trusted()
    if current != accessGranted {
      accessGranted = current
      if current {
        accessError = ""
        accessAttempted = false
      } else {
        syncTask?.cancel()
        syncing = false
      }
    }
    return current
  }

  func checkAgain() {
    if !refreshAccess() { accessError = "macOS hasn’t approved this copy of Orbit yet." }
  }

  func requestAccess() {
    // Only open the privacy pane. Asking AX to present a second prompt here
    // races Settings, and a stale button must never start an unrelated sync.
    guard !openingPrivacy, !refreshAccess() else { return }
    syncTask?.cancel()
    syncing = false
    accessTask?.cancel()
    accessError = ""
    openingPrivacy = true
    dismiss()
    accessTask = Task { [weak self] in
      // Let the nonactivating status panel finish resigning key status.
      do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
      guard !Task.isCancelled, self?.openPrivacyPane() == true else { return }
      // Keep Settings on the requested pane even if a placement is pending.
      // The next explicit Sync now action owns navigation to Menu Bar.
      for _ in 0..<120 {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        if self.refreshAccess() {
          if !self.editing && !self.syncing { self.accessReady() }
          return
        }
      }
    }
  }

  private func openPrivacyPane() -> Bool {
    openingPrivacy = false
    accessAttempted = true
    if refreshAccess() {
      accessReady()
      return false
    }
    guard openPrivacy(Self.privacyPane) else {
      accessError = "Couldn’t open System Settings. Open the pane below manually."
      edit()
      return false
    }
    return true
  }

  func syncAll() {
    for target in Placement.allCases {
      let ids = items.filter {
        journal.placements[$0.id] != nil && journal.requested($0.id) == target
      }.map(\.id)
      journal.request(ids, target)
    }
    startSync()
  }

  func startSync() {
    guard syncEnabled else { return }
    syncTask?.cancel()
    let hasAccess = refreshAccess()
    let companionPending = journal.pending[OrbitUtilities.identifier] != nil
      && OrbitUtilities.shared.caretPlacementCompanion != nil
    guard hasAccess || companionPending else {
      syncing = false
      return
    }
    syncing = true
    syncTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(240))
      guard let self, !Task.isCancelled else { return }
      await self.applyPending()
      guard !Task.isCancelled else { return }
      self.syncing = false
    }
  }

  private func applyPending() async {
    let utilitiesID = OrbitUtilities.identifier
    let companionRequested = journal.pending[utilitiesID] != nil
    if companionRequested, OrbitUtilities.shared.caretPlacementCompanion != nil {
      let target = journal.requested(utilitiesID)
      if await OrbitUtilities.shared.applyCaretPlacement(target), !Task.isCancelled {
        journal.finish(utilitiesID, target, proxy: false)
        changed()
      }
    }
    guard !Task.isCancelled, refreshAccess() else { return }
    if companionRequested && !items.contains(where: {
      $0.id != utilitiesID && journal.pending[$0.id] != nil
    }) { return }
    if MenuBarSettings.settingsPID().flatMap({ MenuBarSettings.snapshot(pid: $0) }) == nil {
      NSWorkspace.shared.open(MenuBarSettings.pane)
    }
    for _ in 0..<16 {
      guard !Task.isCancelled, refreshAccess() else { return }
      if let pid = MenuBarSettings.settingsPID(), let pane = MenuBarSettings.snapshot(pid: pid) {
        let visibleApps = runningApps.map { $0.1 }.filter { item in
          if case .control(let node) = pane.lookup(item) {
            return MenuBarSettings.value(node) == true
          }
          return false
        }
        mergeMenuBarApps(visibleApps, replace: false)
        for item in items {
          if item.id == utilitiesID, OrbitUtilities.shared.caretPlacementCompanion != nil {
            markUnavailable(item, false)
            continue
          }
          let lookup = pane.lookup(item)
          if case .absent = lookup {
            markUnavailable(item, journal.native.contains(item.id))
          } else if case .control = lookup {
            markUnavailable(item, false)
          }
          guard journal.pending[item.id] != nil else { continue }
          guard !Task.isCancelled, refreshAccess() else { return }
          let target = journal.requested(item.id)
          switch lookup {
          case .uncertain: continue
          case .absent:
            guard !journal.native.contains(item.id) else { continue }
            journal.finish(item.id, target, proxy: true)
          case .control(let node):
            guard await MenuBarSettings.set(node, pid: pid, to: target == .bar),
              !Task.isCancelled
            else { continue }
            journal.finish(item.id, target, proxy: false)
          }
          changed()
        }
        return
      }
      try? await Task.sleep(for: .milliseconds(160))
    }
  }
}
