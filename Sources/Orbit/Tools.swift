import SwiftUI
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
  case apps = "Launcher"
  case clipboard = "Clipboard"
  case notes = "Quick notes"
  case snippets = "Snippets"
  case capture = "Capture"
  case color = "Eyedropper"
  case files = "Convert & zip"
  case shortcuts = "Shortcuts"
  case calendar = "Calendar"
  case reminders = "Reminders"
  case clock = "Stopwatch"
  case prompt = "Prompter"
  case sound = "Audio & mic"
  case stats = "System stats"
  case devices = "Devices"
  case windows = "Tile windows"
  case mirror = "Mirror"
  case lyrics = "Lyrics"
  case spectrum = "Visualizer"
  case terminal = "Terminal"
  case usage = "AI usage"
  case keys = "Keyboard"
  case alerts = "Alerts"
  case appearance = "Appearance"
  case suggestions = "Suggestions"
  case utilities = "Orbit Utilities"
  case world = "World clocks"
  case math = "Math pad"
  case cleanup = "Text cleanup"
  case developer = "Dev tools"
  case compare = "Compare text"
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .world: "globe"
    case .math: "function"
    case .cleanup: "text.line.first.and.arrowtriangle.forward"
    case .compare: "arrow.left.arrow.right"
    case .developer: "chevron.left.forwardslash.chevron.right"
    case .utilities: "wrench.and.screwdriver"
    case .apps: "square.grid.2x2.fill"
    case .clipboard: "clipboard"
    case .notes: "note.text"
    case .snippets: "text.quote"
    case .capture: "camera.viewfinder"
    case .color: "eyedropper"
    case .files: "doc.zipper"
    case .shortcuts: "square.stack.3d.up.fill"
    case .calendar: "calendar"
    case .reminders: "list.bullet.circle"
    case .clock: "stopwatch"
    case .prompt: "text.alignleft"
    case .sound: "speaker.wave.2"
    case .stats: "chart.xyaxis.line"
    case .devices: "airpodspro"
    case .windows: "rectangle.split.2x1"
    case .mirror: "video"
    case .lyrics: "quote.bubble"
    case .spectrum: "waveform"
    case .terminal: "terminal"
    case .usage: "chart.bar"
    case .keys: "keyboard"
    case .alerts: "bell"
    case .suggestions: "bubble.left.and.text.bubble.right"
    case .appearance: "gearshape"
    }
  }
  var keywords: String {
    switch self {
    case .world: "time zones timezone utc city meeting planner"
    case .math: "calculator notepad convert percent arithmetic variables units"
    case .cleanup: "workflow trim deduplicate sort lines case whitespace"
    case .compare: "diff differences revisions changes side by side"
    case .developer: "developer json format minify url base64 uuid sha256 hash unix timestamp iso 8601"
    case .utilities: "discover mouse dock windows scroll mixer homebrew uninstaller cleaner ports fan monitor open source"
    case .files: "gif video heic png jpg pdf tiff zip unzip"
    case .clipboard: "ocr copy search"
    case .sound: "mute input output volume"
    case .stats: "cpu memory ram network"
    case .devices: "usb keyboard battery airpods bluetooth eject"
    case .clock: "focus streak history"
    case .alerts: "downloads screenshot guard charge hud haptic api calls"
    case .keys: "knock caps lock clean"
    case .suggestions: "feedback sign in login account email support idea purchase"
    case .appearance: "settings highlight accent colour color hide size lottie notch hover click"
    case .usage: "chatgpt openai tokens quota limits claude codex cursor copilot"
    case .capture: "screenshot"
    default: ""
    }
  }
  static func matches(_ search: String) -> [Tool] {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if term.isEmpty { return allCases }
    return allCases.filter {
      ($0.rawValue + " " + $0.keywords).localizedCaseInsensitiveContains(term)
    }
    .sorted {
      $0.rawValue.localizedCaseInsensitiveHasPrefix(term)
        && !$1.rawValue.localizedCaseInsensitiveHasPrefix(term)
    }
  }
}

extension String {
  fileprivate func localizedCaseInsensitiveHasPrefix(_ value: String) -> Bool {
    lowercased().hasPrefix(value.lowercased())
  }
}

@MainActor final class Workbench: ObservableObject {
  let usage = UsageMonitor()
  let planner = PlannerDraft()
  let comparison = CompareDraft()
  let pad = MathDraft()
  let cleanup = CleanupDraft()
  let developer = DeveloperDraft()
  @Published var started: Date?
  @Published var elapsed: TimeInterval = 0
  @Published var scriptStart: Date?
  @Published var scriptOffset = 0.0
  @Published var speed = 28.0
  @Published var snippets: [String: String] =
    UserDefaults.standard.dictionary(forKey: "snippets") as? [String: String] ?? [:]
  {
    didSet { UserDefaults.standard.set(snippets, forKey: "snippets") }
  }
  func pauseScript() {
    if let scriptStart { scriptOffset += Date().timeIntervalSince(scriptStart) * speed }
    scriptStart = nil
  }
}

struct ToolsView: View {
  @ObservedObject var state: OrbitState
  @ObservedObject private var utilities = OrbitUtilities.shared
  @FocusState var searching: Bool
  var detached = false
  @State private var localTool: Tool?
  @State private var query = ""
  @State private var showLibrary = false
  @State private var editingTools = false
  var current: Tool? { detached ? localTool : state.tool }
  var search: String { detached ? query : state.search }
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  var body: some View {
    VStack(spacing: 12) {
      if let request = utilities.restartRequest, request.route != "audio",
        current == nil || current == .utilities {
        UtilitiesRestartNotice(utilities: utilities, request: request)
      } else if let tool = current {
        HStack {
          Button {
            if detached {
              localTool = nil
              query = ""
            } else {
              state.tool = nil
              state.search = ""
            }
          } label: {
            Label("Tools", systemImage: "chevron.left")
          }.foregroundStyle(peach)
          Spacer()
          Label(tool.displayTitle, systemImage: tool.symbol).font(.headline)
          Spacer()
          if tool != .appearance, let action = QuickAction.catalog.first(where: { $0.tool == tool }) {
            PinControl(state: state, action: action)
          }
          if !detached {
            Button {
              state.detach(.tools)
            } label: {
              Image(systemName: "macwindow.badge.plus").frame(width: 26, alignment: .trailing)
            }.help("Detach this tool")
          }
        }.frame(height: 24)
        if tool == .appearance {
          AppearanceView(state: state) {
            if detached { localTool = nil; query = "" } else { state.tool = nil; state.search = "" }
            editingTools = true
          }
        } else { detail(tool).frame(maxWidth: .infinity, maxHeight: .infinity) }
      } else {
        if !detached && state.showingUtilitiesIntro && search.isEmpty && !editingTools && !showLibrary {
          UtilitiesInvitation(open: { launch(.utilities) }, dismiss: state.dismissUtilitiesIntro)
        }
        if !utilities.error.isEmpty {
          HStack {
            Text(utilities.error).font(.caption).foregroundStyle(peach)
              .fixedSize(horizontal: false, vertical: true)
            Button(action: utilities.dismissError) { Image(systemName: "xmark.circle") }
              .accessibilityLabel("Dismiss Utilities error")
          }
        }
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(peach)
          TextField("Find a tool, tab or snippet", text: detached ? $query : $state.search)
            .textFieldStyle(.plain).focused($searching)
            .onSubmit { runFirst() }
          if search.isEmpty {
            Text("⌃⌥K").foregroundStyle(secondaryInk)
          } else {
            Button {
              if detached { query = "" } else { state.search = "" }
              searching = true
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(secondaryInk)
            }.accessibilityLabel("Clear search")
          }
        }.padding(.horizontal, 12).frame(height: 34)
          .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        let matches = availableTools
        let tabMatches = tabs
        let keys = snippets
        if search.isEmpty || editingTools {
          HStack(spacing: 8) {
            if editingTools {
              Text("Choose what appears in My tools").fontWeight(.medium)
              Spacer()
              Button("Restore defaults") { state.myTools = Tool.starterTools }
              Button("Done") { editingTools = false; showLibrary = false; if detached { query = "" } else { state.search = "" } }.foregroundStyle(peach)
            } else {
              ForEach([false, true], id: \.self) { library in
                Button(library ? "All tools" : "My tools") { showLibrary = library }
                  .buttonStyle(Chip(selected: showLibrary == library)).frame(width: 85)
              }
              Spacer()
              Button("Edit tools") { editingTools = true }.foregroundStyle(peach)
              Button { QuickBarEditor.shared.show(state) } label: {
                Label("Edit tabs", systemImage: "pin")
              }.foregroundStyle(peach)
            }
          }.font(.system(size: 12)).frame(height: 30)
        }
        ScrollView {
          if search.isEmpty && matches.isEmpty {
            Button("Add tools from the library") { editingTools = true }.foregroundStyle(peach).padding()
          }
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 7
          ) {
            ForEach(matches) { tool in
              if editingTools && Tool.library.contains(tool) {
                let included = state.myTools.contains(tool)
                tile(tool.displayTitle, included ? "checkmark.circle.fill" : "circle") {
                  state.toggleTool(tool)
                }.accessibilityAddTraits(included ? .isSelected : [])
              } else {
                HStack(spacing: 1) {
                  if tool == .utilities {
                    tile(tool.displayTitle, tool.symbol) { launch(tool) }
                      .foregroundStyle(peach)
                      .accessibilityHint("Opens Discover in Orbit Utilities")
                      .contextMenu {
                        Button("Browse Utilities catalogue") {
                          if detached { localTool = .utilities } else { state.tool = .utilities }
                        }
                        Button("Open My tools") { utilities.open() }
                      }
                  } else {
                    tile(tool.displayTitle, tool.symbol) { launch(tool) }
                  }
                  if let action = QuickAction.catalog.first(where: {
                    tool == .sound ? $0.tab == .audio : $0.tool == tool
                  }), tool != .appearance {
                    PinControl(state: state, action: action, compact: true)
                      .foregroundStyle(state.quickActionIDs.contains(action.id) ? peach : secondaryInk)
                  }
                }.background(tool == .utilities ? peach.opacity(0.18) : Color.white.opacity(0.05),
                             in: RoundedRectangle(cornerRadius: 9))
              }
            }
            ForEach(tabMatches, id: \.self) { tab in
              tile(tab.rawValue, tab.symbol) { showTab(tab) }
            }
            ForEach(keys, id: \.self) { key in
              tile(key, "text.quote") { copySnippet(key) }
            }
          }
          if search.isEmpty && !editingTools {
            Button { launch(.suggestions) } label: {
              HStack(spacing: 6) {
                Image(systemName: Tool.suggestions.symbol).frame(width: 18).foregroundStyle(peach)
                Text(Tool.suggestions.rawValue).fontWeight(.medium)
                Spacer()
                Text("Share an idea").foregroundStyle(secondaryInk)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(secondaryInk)
              }.font(.system(size: 12)).padding(.horizontal, 8).frame(height: 30)
                .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9)).orbitHover()
            }
            Button(action: OrbitSupport.open) {
              HStack(spacing: 6) {
                Image(systemName: "cup.and.saucer").frame(width: 18).foregroundStyle(peach)
                Text("Buy me a coffee").fontWeight(.medium)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(secondaryInk)
              }.font(.system(size: 12)).padding(.horizontal, 8).frame(height: 30)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9)).orbitHover()
            }.help("Support development on Buy Me a Coffee")
              .accessibilityHint("Opens Buy Me a Coffee in your browser")
          }
          if !search.isEmpty && matches.isEmpty && keys.isEmpty && tabMatches.isEmpty {
            EmptyTool(
              symbol: "magnifyingglass", title: "No matches",
              detail: "Try a tool name, a tab or a snippet shortcut."
            ).padding(.top, 28)
          }
        }
      }
    }.font(.system(size: 13)).tint(peach)
      .onReceive(NotificationCenter.default.publisher(for: .orbitSearch)) { _ in
        if !detached { editingTools = false; searching = true }
      }
  }
  var availableTools: [Tool] {
    let items = search.isEmpty ? (showLibrary || editingTools ? Tool.library : state.myTools)
      : Tool.matches(search)
    return items.filter { ($0 != .utilities || OrbitUtilities.shared.bundle != nil)
      && (!editingTools || Tool.library.contains($0)) }
  }
  var tabs: [Tab] {
    Tab.allCases.filter {
      !editingTools && !search.isEmpty && $0 != .tools
        && $0.rawValue.localizedCaseInsensitiveContains(search)
    }
  }
  var snippets: [String] {
    guard !editingTools && !search.isEmpty else { return [] }
    return state.workbench.snippets.keys.filter {
      !search.isEmpty && $0.localizedCaseInsensitiveContains(search)
    }.sorted()
  }
  func showTab(_ tab: Tab) {
    if detached { state.expanded = true }
    state.chooseTab(tab, reduceMotion: reduceMotion)
  }
  func copySnippet(_ key: String) {
    if let value = state.workbench.snippets[key] {
      ClipboardStore.copy(value)
      if !detached { state.expanded = false }
    }
  }
  func launch(_ tool: Tool) {
    if !detached { state.dismissUtilitiesIntro() }
    switch tool {
    case .utilities: utilities.discover()
    case .sound:
      if detached { localTool = tool } else { state.tool = nil; showTab(.audio) }
    case .capture: state.capture()
    case .color: state.sampleColor()
    case .files:
      showTab(.shelf)
      state.pickFiles()
    default: if detached { localTool = tool } else { state.tool = tool }
    }
  }
  func runFirst() {
    if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
    if editingTools {
      if let first = availableTools.first { state.toggleTool(first) }
    } else if snippets.contains(search) {
      copySnippet(search)
    } else if let first = availableTools.first {
      launch(first)
    } else if let first = tabs.first {
      showTab(first)
    } else if let first = snippets.first {
      copySnippet(first)
    }
  }
  func tile(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
    Button(action: run) {
      HStack(spacing: 6) {
        Image(systemName: symbol).frame(width: 18).foregroundStyle(peach)
        Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        Spacer(minLength: 0)
      }.padding(.horizontal, 8).frame(height: 30)
        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9)).orbitHover()
    }
  }
  @ViewBuilder func detail(_ tool: Tool) -> some View {
    switch tool {
    case .world: WorldPlanner(draft: state.workbench.planner)
    case .compare: ComparePanel(draft: state.workbench.comparison)
    case .math: MathPad(draft: state.workbench.pad)
    case .cleanup: CleanupPanel(draft: state.workbench.cleanup)
    case .developer: DeveloperPanel(draft: state.workbench.developer)
    case .apps, .shortcuts: Launcher(shortcuts: tool == .shortcuts)
    case .notes, .prompt: NotesView(model: state.workbench, prompting: tool == .prompt)
    case .snippets: SnippetView(model: state.workbench)
    case .clock: ProgressViewPanel(state: state, model: state.workbench)
    case .clipboard: ClipboardView(model: state.clipboard)
    case .calendar, .reminders: Agenda(reminders: tool == .reminders)
    case .mirror: MirrorView()
    case .terminal: ShellView()
    case .lyrics: LyricsView(player: state.player)
    case .spectrum: SpectrumView()
    case .usage: UsageView(monitor: state.workbench.usage)
    case .utilities: UtilitiesView()
    case .stats: StatsView()
    case .sound: OrbitAudioView()
    case .devices: DevicesView()
    case .windows: TileView()
    case .keys: KeysView()
    case .alerts: AlertsView()
    case .suggestions: AccountView(account: .shared)
    case .appearance: AppearanceView(state: state)
    case .capture, .files, .color: Button(tool.rawValue) { launch(tool) }.buttonStyle(Chip())
    }
  }
}

extension Notification.Name {
  static let orbitSearch = Notification.Name("OrbitSearch")
}

private struct UtilitiesInvitation: View {
  let open: () -> Void
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      OrbitGlyph().frame(width: 24, height: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text("Explore Orbit Utilities").font(.system(size: 15, weight: .bold))
        Text("Find free Mac tools for everyday tasks.").font(.caption).foregroundStyle(.white.opacity(0.86))
      }
      Spacer(minLength: 0)
      Button(action: open) {
        HStack { Text("Discover"); Image(systemName: "arrow.right") }
          .fontWeight(.semibold).foregroundStyle(.black).padding(.horizontal, 12)
          .frame(height: 32).background(peach, in: RoundedRectangle(cornerRadius: 9))
      }
      Button(action: dismiss) {
        Image(systemName: "xmark").frame(width: 24, height: 28).contentShape(Rectangle())
      }.accessibilityLabel("Dismiss introduction")
    }
    .padding(.horizontal, 12).frame(height: 60)
    .background(LinearGradient(colors: [peach.opacity(0.31), peach.opacity(0.15)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(peach.opacity(0.25)))
  }
}
