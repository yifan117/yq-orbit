import ApplicationServices
import SwiftUI

struct Shortcut: Identifiable {
  let id: String
  let name: String
  let symbol: String
  var url: URL?
  static let system = [
    Shortcut(
      id: "sound", name: "Sound", symbol: "speaker.wave.2",
      url: URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")),
    Shortcut(
      id: "bluetooth", name: "Bluetooth", symbol: "antenna.radiowaves.left.and.right",
      url: URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")),
    Shortcut(
      id: "wifi", name: "Wi-Fi", symbol: "wifi",
      url: URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")),
    Shortcut(
      id: "battery", name: "Battery", symbol: "battery.75",
      url: URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")),
  ]

  static func application(at url: URL) -> Shortcut? {
    guard url.isFileURL, url.pathExtension == "app", let bundle = Bundle(url: url),
      let identifier = bundle.bundleIdentifier, identifier != Bundle.main.bundleIdentifier,
      bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL"
    else { return nil }
    return Shortcut(
      id: identifier, name: url.deletingPathExtension().lastPathComponent, symbol: "app", url: url)
  }

  var image: NSImage {
    if let url, url.isFileURL { return NSWorkspace.shared.icon(forFile: url.path) }
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name) ?? NSImage()
    image.isTemplate = true
    return image
  }
}

enum Placement: String, CaseIterable {
  case bar = "Bar"
  case overflow = "Overflow"
}

@MainActor final class Shortcuts: ObservableObject {
  @Published var useStatusMenus = false {
    didSet { defaults.set(useStatusMenus, forKey: "preferStatusMenus") }
  }
  @Published var openOnHover = true {
    didSet { defaults.set(openOnHover, forKey: "openOnHover") }
  }
  @Published var editing = false
  @Published var editorLimit: CGFloat = 900
  @Published var accessGranted: Bool
  @Published var accessAttempted = false
  @Published var openingPrivacy = false
  @Published var accessError = ""
  let trusted: () -> Bool
  var openPrivacy: (URL) -> Bool = { url in
    guard NSWorkspace.shared.open(url) else { return false }
    if let pid = MenuBarSettings.settingsPID(),
      let settings = NSRunningApplication(processIdentifier: pid)
    {
      if settings.isHidden { settings.unhide() }
      settings.activate(options: [.activateAllWindows])
    }
    return true
  }
  var accessTask: Task<Void, Never>?
  var accessReady: () -> Void = {}
  @Published var syncing = false
  @Published var journal: VisibilityJournal
  var syncEnabled = false
  var syncTask: Task<Void, Never>?
  var edit: () -> Void = {}
  var done: () -> Void = {}
  @Published private(set) var items = Shortcut.system
  var changed: () -> Void = {}
  var dismiss: () -> Void = {}
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard, trusted: @escaping () -> Bool = { AXIsProcessTrusted() })
  {
    self.trusted = trusted
    self.accessGranted = trusted()
    self.defaults = defaults
    journal = VisibilityJournal(defaults)
    openOnHover = defaults.object(forKey: "openOnHover") as? Bool ?? true
    useStatusMenus = defaults.bool(forKey: "preferStatusMenus")
    let apps =
      defaults.stringArray(forKey: "apps")
      ?? ["ChatGPT", "Raycast", "SoundSource", "Rectangle"].map { "/Applications/" + $0 + ".app" }
    for path in apps.prefix(20) {
      if let item = Shortcut.application(at: URL(fileURLWithPath: path)),
        !items.contains(where: { $0.id == item.id })
      {
        items.append(item)
      }
    }
  }

  var overflow: [Shortcut] { items.filter { placement($0) == .overflow } }
  var pinned: [Shortcut] { items.filter { placement($0) == .bar } }

  func placement(_ item: Shortcut) -> Placement { journal.placement(item.id) }

  func place(_ item: Shortcut, _ destination: Placement) {
    move([item], to: destination)
  }

  func movePinsToOverflow() { move(items, to: .overflow) }
  func clearDrawer() { move(items, to: .bar) }

  func canMove(to target: Placement) -> Bool {
    items.contains { journal.requested($0.id) != target }
  }

  private func move(_ candidates: [Shortcut], to target: Placement) {
    let ids = candidates.filter { journal.requested($0.id) != target }.map(\.id)
    guard !ids.isEmpty else { return }
    journal.request(ids, target)
    if syncEnabled {
      startSync()
    } else {
      // Isolated previews and tests do not control the host menu bar.
      for id in ids { journal.finish(id, target, proxy: false) }
      changed()
    }
  }

  func addApplication() {
    let picker = NSOpenPanel()
    picker.directoryURL = URL(fileURLWithPath: "/Applications")
    picker.allowedContentTypes = [.applicationBundle]
    picker.prompt = "Add shortcut"
    guard picker.runModal() == .OK, let url = picker.url, let item = Shortcut.application(at: url)
    else { return }
    if !items.contains(where: { $0.id == item.id }) {
      items.append(item)
      defaults.set(
        items.compactMap { $0.url?.isFileURL == true ? $0.url?.path : nil }, forKey: "apps")
    }
    place(item, .overflow)
  }

  // Address only the selected app and a single unambiguous status item.
  // Do not guess which action to invoke in apps that own multiple items.
  private func openStatusMenu(_ item: Shortcut, at url: URL) -> Bool {
    guard useStatusMenus, AXIsProcessTrusted(),
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: item.id)
        .first(where: { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL })
    else { return false }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 0.4)
    var rawBar: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(target, kAXExtrasMenuBarAttribute as CFString, &rawBar)
        == .success,
      let rawBar, CFGetTypeID(rawBar) == AXUIElementGetTypeID()
    else { return false }
    let bar = rawBar as! AXUIElement
    var rawItems: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &rawItems) == .success,
      let children = rawItems as? [AXUIElement], children.count == 1,
      let child = children.first
    else { return false }
    var owner: pid_t = 0
    guard AXUIElementGetPid(child, &owner) == .success, owner == app.processIdentifier else {
      return false
    }
    return AXUIElementPerformAction(child, kAXPressAction as CFString) == .success
  }

  func launch(_ item: Shortcut) {
    dismiss()
    guard let url = item.url else { return }
    if url.isFileURL {
      guard Shortcut.application(at: url)?.id == item.id else {
        NSSound.beep()
        return
      }
      if openStatusMenu(item, at: url) { return }
      NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
        if error != nil { DispatchQueue.main.async { NSSound.beep() } }
      }
    } else {
      NSWorkspace.shared.open(url)
    }
  }
}

struct DrawerView: View {
  @ObservedObject var model: Shortcuts
  var quit: () -> Void
  private var editorControlsHeight: CGFloat {
    var height: CGFloat = model.accessGranted ? 248 : 264
    if !model.accessGranted && model.accessAttempted { height += 77 }
    if !model.accessError.isEmpty { height += 36 }
    if !model.pendingNames.isEmpty { height += 38 }
    return height
  }
  var body: some View {
    if model.editing && model.editorLimit < editorControlsHeight + 110 {
      ScrollView { content.fixedSize(horizontal: false, vertical: true) }
        .frame(width: 317, height: model.editorLimit)
        .background(panelBlack, in: RoundedRectangle(cornerRadius: 19))
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .preferredColorScheme(.dark)
    } else {
      content
    }
  }
  private var content: some View {
    VStack(spacing: 10) {
      if model.editing {
        HStack {
          Text("Menu bar shortcuts").font(.headline)
          Spacer()
          Button("Done", action: model.done).foregroundStyle(peach)
        }
        ScrollView {
          LazyVStack(spacing: 6) {
            ForEach(model.items) { item in
              HStack {
                Image(nsImage: item.image).resizable().scaledToFit().frame(width: 19, height: 19)
                Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                if let requested = model.journal.pending[item.id] {
                  Image(systemName: "clock").foregroundStyle(peach).help(
                    "Pending move to " + requested)
                }
                Spacer()
                HStack(spacing: 1) {
                  ForEach(Placement.allCases, id: \.self) { destination in
                    Button {
                      model.place(item, destination)
                    } label: {
                      Text(destination.rawValue).font(.system(size: 11, weight: .medium))
                        .frame(width: destination == .overflow ? 72 : 54, height: 23)
                        .background(
                          model.placement(item) == destination ? peach.opacity(0.19) : .clear,
                          in: RoundedRectangle(cornerRadius: 7)
                        )
                        .foregroundStyle(
                          model.placement(item) == destination ? peach : secondaryInk
                        )
                        .contentShape(Rectangle())
                    }.accessibilityLabel(item.name + " " + destination.rawValue)
                      .accessibilityAddTraits(
                        model.placement(item) == destination ? .isSelected : [])
                  }
                }.padding(2).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
              }
            }
          }
        }.frame(
          height: min(
            269, CGFloat(model.items.count) * 33, max(62, model.editorLimit - editorControlsHeight))
        )
        HStack {
          Button("Add app…") { model.addApplication() }.disabled(model.items.count >= 24)
          Spacer()
          Button("Return all to bar") { model.clearDrawer() }.disabled(!model.canMove(to: .bar))
        }.foregroundStyle(peach)
        Divider()
        HStack {
          Button("Move all to overflow") { model.movePinsToOverflow() }
            .foregroundStyle(peach).disabled(!model.canMove(to: .overflow))
          Spacer()
          Toggle("Open on hover", isOn: $model.openOnHover)
            .toggleStyle(.switch).controlSize(.small)
        }
        Toggle("Prefer original status menus", isOn: $model.useStatusMenus)
          .toggleStyle(.switch).controlSize(.small)
          .onChange(of: model.useStatusMenus) { _, enabled in
            if enabled && !model.refreshAccess() { model.requestAccess() }
          }
        VStack(alignment: .leading, spacing: 5) {
          HStack {
            Text("macOS menu bar").fontWeight(.medium)
            Spacer()
            if model.syncing {
              Text("Syncing…").foregroundStyle(secondaryInk)
            } else if model.accessGranted {
              Button("Sync now", action: model.syncAll).foregroundStyle(peach)
            } else {
              Button(
                model.openingPrivacy ? "Opening…" : "Allow access…", action: model.requestAccess
              )
              .foregroundStyle(peach).disabled(model.openingPrivacy)
            }
          }
          if !model.pendingNames.isEmpty && !model.syncing {
            Text("Pending: " + model.pendingNames).lineLimit(2).truncationMode(.tail)
              .help(model.pendingNames).foregroundStyle(peach)
          }
          if model.accessGranted {
            Text("Access granted · Choose Sync now to check your menu bar.").foregroundStyle(
              secondaryInk)
          } else {
            if !model.accessError.isEmpty { Text(model.accessError).foregroundStyle(peach) }
            Text("Enable Orbit in Privacy & Security → " + Shortcuts.accessPaneName + ".")
              .foregroundStyle(secondaryInk)
            if model.accessAttempted {
              Text(
                "Already on? Remove the old Orbit entry and add this copy with +. Reopen Orbit if prompted."
              )
              .foregroundStyle(secondaryInk)
              HStack {
                Button("Show Orbit in Finder") {
                  model.dismiss()
                  NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                Spacer()
                Button("Check again") { model.checkAgain() }
              }.foregroundStyle(peach)
            }
          }
        }.fixedSize(horizontal: false, vertical: true)
          .task {
            // The editor can stay open across permission changes, including revocation.
            while !Task.isCancelled {
              model.refreshAccess()
              do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
          }
        HStack {
          Button("Menu Bar settings ↗") {
            model.dismiss()
            if let url = URL(
              string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")
            {
              NSWorkspace.shared.open(url)
            }
          }
          Spacer()
          Button("Quit Orbit", action: quit)
        }.foregroundStyle(peach)
      } else {
        HStack(spacing: 6) {
          if model.overflow.isEmpty {
            Text("Nothing to show").foregroundStyle(secondaryInk).padding(.horizontal, 10)
          } else {
            LazyVGrid(
              columns: Array(
                repeating: GridItem(.fixed(34), spacing: 3), count: min(6, model.overflow.count)),
              spacing: 4
            ) {
              ForEach(model.overflow) { item in
                Button {
                  model.launch(item)
                } label: {
                  Image(nsImage: item.image).resizable().scaledToFit().frame(width: 22, height: 22)
                    .frame(width: 34, height: 34).contentShape(Rectangle())
                }.orbitHover().help(item.name).accessibilityLabel(item.name)
                  .contextMenu {
                    Button("Move to menu bar") { model.place(item, .bar) }
                  }
              }
            }.frame(width: CGFloat(min(6, model.overflow.count)) * 37)
          }
          Button {
            model.edit()
          } label: {
            Image(systemName: "pencil").frame(width: 31, height: 31).background(
              .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
          }.orbitHover().help("Edit menu bar shortcuts").accessibilityLabel(
            "Edit menu bar shortcuts")
        }
      }
    }.font(.system(size: 12)).foregroundStyle(.white).buttonStyle(.plain)
      .padding(model.editing ? 15 : 8).frame(width: model.editing ? 317 : nil)
      .background(panelBlack, in: RoundedRectangle(cornerRadius: 19))
      .preferredColorScheme(.dark)
  }
}
