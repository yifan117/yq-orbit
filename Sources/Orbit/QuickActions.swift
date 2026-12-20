import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Stable destinations, independent of the order currently shown in the bar.
struct QuickAction: Identifiable, Equatable {
  let id: String
  let tab: Tab
  let tool: Tool?
  var title: String { tool?.displayTitle ?? tab.rawValue }
  var symbol: String { tool?.symbol ?? tab.symbol }
  var opensPage: Bool { tool != .capture && tool != .color && tool != .files }
  static let maximum = 5
  static let defaults = ["tab:music", "tab:shelf", "tab:focus", "tab:awake", "tab:tools"]
  static let catalog: [QuickAction] = Tab.allCases.map {
    QuickAction(id: "tab:" + String(describing: $0).lowercased(), tab: $0, tool: nil)
  } + Tool.allCases.filter { $0 != .sound }.map {
    QuickAction(id: "tool:" + $0.rawValue, tab: .tools, tool: $0)
  }

  static func sanitized(_ value: [String]) -> [String] {
    var seen = Set<String>()
    let migrated = value.map { id in
      id == "tool:" + Tool.legacyUtilitiesTitle ? "tool:" + Tool.utilities.rawValue : id
    }
    return Array(migrated.filter { id in
      catalog.contains { $0.id == id } && seen.insert(id).inserted
    }.prefix(maximum))
  }

  static func moved(_ ids: [String], id: String, offset: Int) -> [String] {
    var result = sanitized(ids)
    guard let from = result.firstIndex(of: id), result.indices.contains(from + offset) else { return result }
    result.swapAt(from, from + offset)
    return result
  }
}

extension OrbitState {
  var pinnedActions: [QuickAction] {
    quickActionIDs.compactMap { id in QuickAction.catalog.first { $0.id == id } }
  }

  func pin(_ action: QuickAction) {
    guard quickActionIDs.count < QuickAction.maximum, !quickActionIDs.contains(action.id) else { return }
    quickActionIDs.append(action.id)
  }

  func perform(_ action: QuickAction, reduceMotion: Bool) {
    if let tool = action.tool {
      switch tool {
      case .capture: capture(); return
      case .color: sampleColor(); return
      case .files: select(.shelf, reduceMotion: reduceMotion); pickFiles(); return
      default: self.tool = tool
      }
      search = ""
    } else if action.tab == .tools {
      tool = nil
      search = ""
    }
    chooseTab(action.tab, reduceMotion: reduceMotion)
  }

  func isSelected(_ action: QuickAction) -> Bool {
    guard action.tab == tab else { return false }
    if let tool = action.tool { return tool == self.tool }
    if tab == .tools && self.tool == .appearance { return false }
    return tab != .tools || !pinnedActions.contains { $0.tool != nil && $0.tool == self.tool }
  }
}

struct QuickActionBar: View {
  @ObservedObject var state: OrbitState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Namespace private var selection

  var body: some View {
    HStack(spacing: 1) {
      ForEach(state.pinnedActions) { action in
        Button { state.perform(action, reduceMotion: reduceMotion) } label: {
          let active = state.isSelected(action) || (action.tab == .awake && state.awake != nil)
          let icon = Image(systemName: action.symbol).foregroundStyle(active ? peach : secondaryInk)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
              icon
              Text(action.title).tracking(-0.18).lineLimit(1)
            }.fixedSize()
            icon
          }
          .padding(.horizontal, 6)
          .frame(height: 31)
          .foregroundStyle(state.isSelected(action) ? .white : secondaryInk)
          .background {
            if state.isSelected(action) {
              RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.13))
                .matchedGeometryEffect(id: "quick-action", in: selection)
            }
          }
          .contentShape(Rectangle()).orbitHover()
        }
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(state.isSelected(action) ? .isSelected : [])
        .help(action.title)
        .contextMenu {
          Button("Remove from quick actions") { state.quickActionIDs.removeAll { $0 == action.id } }
          Button("Move left") { state.quickActionIDs = QuickAction.moved(state.quickActionIDs, id: action.id, offset: -1) }
            .disabled(state.quickActionIDs.first == action.id)
          Button("Move right") { state.quickActionIDs = QuickAction.moved(state.quickActionIDs, id: action.id, offset: 1) }
            .disabled(state.quickActionIDs.last == action.id)
          Divider()
          if action.opensPage {
            Button("Detach " + action.title) {
              state.perform(action, reduceMotion: true)
              state.detach(action.tab)
            }
          }
          Button("Customize quick actions…") { QuickBarEditor.shared.show(state) }
        }
      }
      if state.pinnedActions.isEmpty {
        Button("Pin tabs…") { QuickBarEditor.shared.show(state) }.foregroundStyle(peach)
      }
      Menu {
        ForEach(QuickAction.catalog.filter { $0.tool == nil }) { action in
          Button { state.perform(action, reduceMotion: reduceMotion) } label: {
            Label(action.title, systemImage: action.symbol)
          }
        }
        Divider()
        Button("Customize quick actions…") { QuickBarEditor.shared.show(state) }
      } label: {
        Image(systemName: "ellipsis").frame(width: 21, height: 31).contentShape(Rectangle())
          .foregroundStyle(state.pinnedActions.contains(where: state.isSelected) || (state.tab == .tools && state.tool == .appearance) ? secondaryInk : peach)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("More tabs and customize quick actions")
      Button { state.openTools(.appearance) } label: {
        Image(systemName: "gearshape").font(.system(size: 14, weight: .medium))
          .foregroundStyle(state.tab == .tools && state.tool == .appearance ? peach : secondaryInk)
          .frame(width: 28, height: 31).contentShape(Rectangle()).orbitHover()
      }.accessibilityLabel("Settings").help("Settings")
    }
    .font(.system(size: 11, weight: .medium)).padding(4)
    .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
  }
}

/// A separate window survives hover dismissal of the notch.
@MainActor final class QuickBarEditor {
  static let shared = QuickBarEditor()
  private var window: NSWindow?
  func show(_ state: OrbitState) {
    if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 540),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Customize quick actions"
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 430, height: 420)
    window.contentView = NSHostingView(rootView: QuickBarSettings(state: state, close: { [weak window] in window?.close() }))
    window.center()
    self.window = window
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}

struct QuickBarSettings: View {
  @ObservedObject var state: OrbitState
  var close: () -> Void = {}
  @State private var query = ""
  @State private var draggedID: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Your quick actions").font(.title2.bold())
        Spacer()
        Button("Done", action: close)
      }
      Text("Pin up to five tabs or tools. Drag to reorder or choose Pin to replace a tab.")
        .font(.callout).foregroundStyle(.secondary)
      if state.pinnedActions.isEmpty { Text("No pinned actions. Use More to open a tab.").foregroundStyle(.secondary) }
      ForEach(state.pinnedActions) { action in
        HStack {
          Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).accessibilityHidden(true)
          Label(action.title, systemImage: action.symbol)
          Spacer()
          Button { state.quickActionIDs = QuickAction.moved(state.quickActionIDs, id: action.id, offset: -1) } label: {
            Image(systemName: "arrow.up")
          }.disabled(state.quickActionIDs.first == action.id).accessibilityLabel("Move " + action.title + " earlier")
          Button { state.quickActionIDs = QuickAction.moved(state.quickActionIDs, id: action.id, offset: 1) } label: {
            Image(systemName: "arrow.down")
          }.disabled(state.quickActionIDs.last == action.id).accessibilityLabel("Move " + action.title + " later")
          Button { state.quickActionIDs.removeAll { $0 == action.id } } label: {
            Image(systemName: "minus.circle")
          }.accessibilityLabel("Unpin " + action.title)
        }
        .onDrag {
          draggedID = action.id
          return NSItemProvider(object: action.id as NSString)
        }
        .onDrop(of: [UTType.text], isTargeted: nil) { _ in
          guard let id = draggedID, id != action.id,
                let from = state.quickActionIDs.firstIndex(of: id),
                let to = state.quickActionIDs.firstIndex(of: action.id) else { return false }
          var ids = state.quickActionIDs
          let moving = ids.remove(at: from)
          ids.insert(moving, at: to)
          state.quickActionIDs = ids
          draggedID = nil
          return true
        }
      }
      Divider()
      TextField("Find a tab or tool", text: $query).textFieldStyle(.roundedBorder)
      ScrollView {
        LazyVStack(spacing: 9) {
          ForEach(QuickAction.catalog.filter {
            !state.quickActionIDs.contains($0.id) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
          }) { action in
            HStack {
              Label(action.title, systemImage: action.symbol)
              Spacer()
              PinControl(state: state, action: action)
            }
          }
        }.padding(.trailing, 4)
      }
      HStack {
        Text("\(state.quickActionIDs.count) of \(QuickAction.maximum) pinned").foregroundStyle(.secondary)
        Spacer()
        Button("Restore default bar") { state.quickActionIDs = QuickAction.defaults }
      }.font(.caption)
    }.padding(22).frame(minWidth: 400, minHeight: 380).onExitCommand(perform: close)
  }
}
